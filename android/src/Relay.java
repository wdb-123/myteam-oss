package sale.myteam.android;

import android.content.*;
import android.os.*;
import android.security.keystore.*;
import java.io.*;
import java.net.*;
import java.security.*;
import java.security.spec.PKCS8EncodedKeySpec;
import java.util.concurrent.*;
import javax.crypto.*;
import javax.crypto.spec.GCMParameterSpec;
import org.json.*;
import static java.nio.charset.StandardCharsets.UTF_8;

/** One foreground connection. Never queue tasks across a disconnect. */
final class Relay {
    interface Listener { void event(JSONObject data); }
    static JSONObject obj(Object... kv) {
        JSONObject json = new JSONObject();
        try { for (int i=0;i<kv.length;i+=2) json.put((String)kv[i],kv[i+1]); }
        catch (JSONException invalid) { throw new IllegalArgumentException(invalid); }
        return json;
    }

    private final Handler ui = new Handler(Looper.getMainLooper());
    private final ExecutorService writes = Executors.newSingleThreadExecutor();
    private final SharedPreferences prefs;
    private final Listener listener;
    private volatile int generation;
    private volatile Channel channel;
    private volatile String token;
    private volatile HttpURLConnection pollConnection;
    private volatile Thread reader;
    private volatile long cursor;
    private boolean foreground, pairing, closed;
    private static final String ALIAS = "myteam-pair-v1";

    Relay(Context context, Listener listener) {
        this.listener = listener;
        prefs = context.getSharedPreferences("pair", Context.MODE_PRIVATE);
    }

    private static SecretKey vault(boolean create) throws Exception {
        KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
        ks.load(null);
        if (ks.containsAlias(ALIAS)) return (SecretKey)ks.getKey(ALIAS,null);
        if (!create) throw new InvalidKeyException();
        KeyGenerator gen = KeyGenerator.getInstance("AES","AndroidKeyStore");
        gen.init(new KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes("GCM").setEncryptionPaddings("NoPadding").setKeySize(256).build());
        return gen.generateKey();
    }

    private void save(JSONObject session) throws Exception {
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE,vault(true));
        String box = Channel.encode(cipher.getIV()) + "." + Channel.encode(cipher.doFinal(session.toString().getBytes(UTF_8)));
        if (!prefs.edit().putString("session",box).commit()) throw new IOException();
    }

    private JSONObject load() throws Exception {
        String[] box = prefs.getString("session","").split("[.]");
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE,vault(false),new GCMParameterSpec(128,Channel.decode(box[0])));
        return new JSONObject(new String(cipher.doFinal(Channel.decode(box[1])),UTF_8));
    }

    static final class Failure extends IOException {
        final boolean expired;
        Failure(String text, boolean expired) { super(text); this.expired = expired; }
    }

    private JSONObject api(String path, JSONObject data, String auth) throws Exception {
        HttpURLConnection c = (HttpURLConnection)new URL("https://myteam.sale/api/remote/"+path).openConnection();
        c.setInstanceFollowRedirects(false);
        c.setConnectTimeout(12000);
        c.setReadTimeout(data==null ? 45000 : 16000);
        c.setUseCaches(false);
        if (auth!=null) c.setRequestProperty("Authorization","Bearer "+auth);
        if (data==null && Thread.currentThread()==reader) pollConnection=c;
        try {
            if (data!=null) {
                c.setRequestMethod("POST");
                c.setDoOutput(true);
                c.setRequestProperty("Content-Type","application/json");
                byte[] bytes=data.toString().getBytes(UTF_8);
                c.setFixedLengthStreamingMode(bytes.length);
                try (OutputStream out=c.getOutputStream()) { out.write(bytes); }
            }
            int status=c.getResponseCode();
            if (status==401) throw new Failure("配对已失效，请重新连接。",true);
            try (InputStream input=status==200 ? c.getInputStream() : c.getErrorStream()) {
                if (input==null) throw new IOException();
                ByteArrayOutputStream out=new ByteArrayOutputStream();
                byte[] buffer=new byte[8192];
                for(int n;(n=input.read(buffer))!=-1;) {
                    if (out.size()+n>8*1024*1024) throw new IOException();
                    out.write(buffer,0,n);
                }
                JSONObject result=new JSONObject(out.toString("UTF-8"));
                if (status!=200) throw new Failure(result.optString("message","服务暂时不可用，请稍后重试。"),
                    "pair_locked".equals(result.optString("error")));
                return result;
            }
        } finally {
            c.disconnect();
            if (pollConnection==c) pollConnection=null;
        }
    }

    void claim(String raw) {
        if (pairing || prefs.contains("session")) return;
        pairing=true;
        listener.event(obj("t","state","state","claiming"));
        writes.execute(()->{
            String error=null;
            try {
                String code=raw.trim();
                KeyPair pair=Channel.generate();
                String pub=Channel.encode(Channel.point(pair));
                JSONObject body=obj("publicKey",pub);
                if (code.startsWith("myteam-pair-v1:") && code.length()<=1024) {
                    JSONObject invite=new JSONObject(new String(Channel.decode(code.substring("myteam-pair-v1:".length())),UTF_8));
                    long remaining=invite.getLong("expires")-System.currentTimeMillis()/1000;
                    if (remaining<=0 || remaining>150) throw new Failure("二维码已过期，请在 Mac 上刷新。",false);
                    body.put("mac",invite.getString("mac")).put("macKey",invite.getString("publicKey"));
                    code=invite.getString("code");
                }
                if (!code.matches("[0-9]{8}")) throw new Failure("请扫描 Myteam 二维码或输入 8 位配对码。",false);
                JSONObject r=api("claim",body.put("code",code),null);
                String mac=r.getString("mac"), peer=r.getString("publicKey");
                Channel.peer(peer);
                if (!r.getString("token").startsWith("mtpair.") || mac.isEmpty() ||
                    (body.has("mac") && (!mac.equals(body.getString("mac")) || !peer.equals(body.getString("macKey")))))
                    throw new Failure("Mac 身份不匹配，请重新扫码。",false);
                save(obj("token",r.getString("token"),"mac",mac,"peer",peer,"pub",pub,
                         "key",Channel.encode(pair.getPrivate().getEncoded())));
            } catch (Failure e) { error=e.getMessage(); }
              catch (Exception e) { error="配对未完成，请检查网络并刷新 Mac 配对码。"; }
            String message=error;
            ui.post(()->{
                pairing=false;
                if (closed) return;
                if (message!=null) listener.event(obj("t","state","state","pair","text",message));
                else if (foreground) start();
            });
        });
    }

    void start() {
        foreground=true;
        if (pairing || closed || reader!=null) return;
        if (!prefs.contains("session")) { listener.event(obj("t","state","state","pair")); return; }
        int run=++generation;
        reader=new Thread(()->listen(run),"myteam-poll");
        reader.start();
    }

    void stop() {
        foreground=false;
        ++generation;
        channel=null;
        if (reader!=null) reader.interrupt();
        reader=null;
        HttpURLConnection old=pollConnection;
        if (old!=null) new Thread(old::disconnect).start();
    }

    void close() { closed=true; stop(); writes.shutdown(); }

    void forget() {
        if(pairing) return;
        stop();
        cursor=0;
        token=null;
        prefs.edit().clear().apply();
        listener.event(obj("t","state","state","pair","reset",true));
        foreground=true;
    }

    private void post(int run, JSONObject packet) {
        ui.post(()->{ if (run==generation) listener.event(packet); });
    }

    private void listen(int run) {
        JSONObject saved;
        try { saved=load(); }
        catch(Exception e) { post(run,obj("t","state","state","invalid","text","无法读取本机配对，请重新连接。")); return; }
        String auth=saved.optString("token"), mac=saved.optString("mac"), peer=saved.optString("peer"), pub=saved.optString("pub");
        int delay=1;
        while (run==generation) {
            try {
                post(run,obj("t","state","state","connecting"));
                String phone=api("devices",obj("kind","phone","name","Myteam · Android","publicKey",pub),auth)
                    .getJSONObject("device").getString("id");
                PrivateKey key=KeyFactory.getInstance("EC").generatePrivate(new PKCS8EncodedKeySpec(Channel.decode(saved.getString("key"))));
                Channel link=new Channel(key,peer,mac,phone);
                String check=Channel.confirmation(peer,pub), previous="";
                int wait=0;
                while(run==generation) {
                    JSONObject page=api("poll?after="+cursor+"&wait="+wait,null,auth);
                    if(run!=generation) return;
                    JSONObject host=null;
                    JSONArray list=page.getJSONArray("devices");
                    for(int i=0;i<list.length();i++) {
                        JSONObject d=list.getJSONObject(i);
                        if(mac.equals(d.optString("id")) && "mac".equals(d.optString("kind")) && peer.equals(d.optString("publicKey"))) host=d;
                    }
                    if(host==null || !host.optString("link").matches("approved|pending"))
                        throw new Failure("Mac 已取消配对或身份有变化，请重新配对。",true);
                    boolean approved=host.getString("link").equals("approved");
                    String state=!approved?"pending":host.optBoolean("online")?"online":"offline";
                    if(run!=generation) return;
                    token=auth;
                    channel="online".equals(state)?link:null;
                    if(!previous.equals(state)) post(run,obj("t","state","state",state,"check",check,"name",host.optString("name")));
                    previous=state;
                    wait=!approved?3:channel==null?6:25;
                    JSONArray messages=page.getJSONArray("messages");
                    for(int i=0;i<messages.length();i++) {
                        JSONObject m=messages.getJSONObject(i);
                        long id=m.getLong("id");
                        JSONObject packet=null;
                        if(approved && mac.equals(m.optString("from"))) {
                            try {
                                packet=new JSONObject(link.open(m.getString("body")));
                                if(packet.optInt("v")!=1) packet=null;
                            } catch(Exception invalid) { packet=null; }
                        }
                        JSONObject value=packet;
                        ui.post(()->{
                            if(run!=generation || id<=cursor) return;
                            if(value!=null) listener.event(value);
                            cursor=id;
                        });
                    }
                    if(messages.length()>0) {
                        CountDownLatch delivered=new CountDownLatch(1);
                        ui.post(delivered::countDown);
                        delivered.await();
                    }
                    delay=1;
                }
            } catch(Exception e) {
                if(run!=generation) return;
                channel=null;
                if(e instanceof Failure && ((Failure)e).expired) {
                    post(run,obj("t","state","state","invalid","text",e.getMessage()));
                    return;
                }
                post(run,obj("t","state","state","retry"));
                try { Thread.sleep(delay*1000L); } catch(InterruptedException done) {return;}
                delay=Math.min(30,delay*2);
            }
        }
    }

    void send(JSONObject packet) {
        Channel link=channel;
        String auth=token;
        int run=generation;
        JSONObject failed=obj("t","sendFailed","id",packet.optString("id"),"kind",packet.optString("t"));
        if(link==null) { listener.event(failed); return; }
        writes.execute(()->{
            if(run!=generation || channel!=link) { post(run,failed); return; }
            try {
                packet.put("v",1).put("ts",System.currentTimeMillis());
                api("messages",obj("to",link.mac,"body",link.seal(packet.toString())),auth);
            } catch(Exception e) { post(run,failed); }
        });
    }
}
