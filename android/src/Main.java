package sale.myteam.android;

import android.Manifest;
import android.app.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.graphics.*;
import android.graphics.pdf.PdfRenderer;
import android.net.Uri;
import android.os.*;
import android.view.*;
import android.webkit.*;
import android.widget.*;
import java.io.*;
import java.util.*;
import org.json.*;
import static java.nio.charset.StandardCharsets.UTF_8;

public final class Main extends Activity {
    private Relay relay;
    private PaperReader reader;
    private LocalLibrary downloads;
    private String exporting;
    private WebView web;
    private boolean active,loaded,imeVisible,transferring;
    private final Handler timer=new Handler(Looper.getMainLooper());
    private final Object paperLock=new Object();
    private volatile PaperFetch fetch;
    private final Runnable expire=()->{
        transferLease(false);
        event(Relay.obj("t","downloadExpired"));
    };
    private void transferLease(boolean enabled) {
        timer.removeCallbacks(expire);
        if(enabled)timer.postDelayed(expire,120000);
        if(enabled==transferring)return;
        transferring=enabled;
        Intent service=new Intent(this,PaperService.class);
        if(enabled){
            try { startForegroundService(service); }
            catch(IllegalStateException | SecurityException unavailable){ /* foreground-only fallback */ }
        } else {
            cancelFetch();
            stopService(service);
            if(!active)relay.stop();
        }
    }
    private void cancelFetch(){
        synchronized(paperLock){
            if(fetch!=null)fetch.cancel();
            fetch=null;
        }
    }
    private void directPDF(String token,String number,String metadata) {
        if(!transferring||isDestroyed())return;
        cancelFetch();
        PaperFetch worker=new PaperFetch();
        fetch=worker;
        new Thread(()->{
            try {
                JSONObject row=new JSONObject(metadata);
                worker.fetch(number,downloads,row.getString("key"),size->{
                    if(fetch!=worker)throw new InterruptedIOException();
                    return row.put("size",size).put("saved",System.currentTimeMillis()).toString();
                },(size,total)->timer.post(()->{
                    if(fetch==worker)event(Relay.obj("t","paperProgress","id",token,"size",size,"total",total));
                }));
                timer.post(()->{
                    if(fetch!=worker)return;
                    fetch=null;
                    event(Relay.obj("t","paperSaved","id",token,"row",row));
                });
            } catch(Exception error){
                timer.post(()->{
                    if(fetch!=worker)return;
                    fetch=null;
                    event(Relay.obj("t","paperFallback","id",token));
                });
            }
        },"paper-download").start();
    }
    private String asset(String name) throws IOException { return new String(assetBytes(name),UTF_8); }
    private byte[] assetBytes(String name) throws IOException {
        try (InputStream in=getAssets().open(name); ByteArrayOutputStream out=new ByteArrayOutputStream()) {
            byte[] buf=new byte[16384];
            for(int n;(n=in.read(buf))!=-1;) out.write(buf,0,n);
            return out.toByteArray();
        }
    }

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        downloads=new LocalLibrary(getFilesDir());
        if(state!=null)exporting=state.getString("exporting");
        relay=new Relay(this,this::event);
        FrameLayout frame=new FrameLayout(this);
        frame.setBackgroundColor(0xfffef9ee);
        web=new WebView(this);
        frame.addView(web);
        frame.setOnApplyWindowInsetsListener((v,insets)->{
            if(Build.VERSION.SDK_INT>=30) {
                android.graphics.Insets edges=insets.getInsets(WindowInsets.Type.systemBars()|WindowInsets.Type.ime()|WindowInsets.Type.displayCutout());
                v.setPadding(edges.left,edges.top,edges.right,edges.bottom);
                // System Back can dismiss the keyboard while WebView keeps the editor focused.
                boolean visible=insets.isVisible(WindowInsets.Type.ime());
                if(imeVisible && !visible && loaded) web.evaluateJavascript("window.keyboardClosed?.()",null);
                imeVisible=visible;
                return WindowInsets.CONSUMED;
            }
            return v.onApplyWindowInsets(insets);
        });
        if(Build.VERSION.SDK_INT>=30) getWindow().setDecorFitsSystemWindows(false);
        web.setBackgroundColor(0xfffef9ee);
        WebSettings s=web.getSettings();
        s.setAllowFileAccess(false);
        s.setAllowContentAccess(false);
        s.setBlockNetworkLoads(true);
        s.setJavaScriptEnabled(true);
        s.setCacheMode(WebSettings.LOAD_NO_CACHE);
        web.addJavascriptInterface(new Actions(),"Phone");
        web.setWebViewClient(new WebViewClient(){
            @Override public boolean shouldOverrideUrlLoading(WebView v,WebResourceRequest request){ return true; }
            @Override public void onPageFinished(WebView v,String url) {
                if(active && !loaded) relay.start();
                loaded=true;
            }
        });
        setContentView(frame);
        try {
            // Only packaged assets execute. All relay data goes through a JSON string at runtime.
            StringBuilder source=new StringBuilder();
            for(String file:new String[]{"remote-math.js","remote-markdown.js","Transcript.js","portraits.js","paper-peer.js","client.js"})
                source.append(asset(file)).append("\n;\n");
            String icon;
            try(InputStream in=getAssets().open("icon.png")) {
                Bitmap bmp=BitmapFactory.decodeStream(in);
                ByteArrayOutputStream png=new ByteArrayOutputStream();
                Bitmap.createScaledBitmap(bmp,192,192,true).compress(Bitmap.CompressFormat.PNG,100,png);
                icon=Channel.encode(png.toByteArray());
            }
            String shell=asset("shell.html");
            for(String logo:new String[]{"chatgpt","cursor","claude"})
                shell=shell.replace("@@"+logo+"@@",Channel.encode(assetBytes(logo+".png")));
            String template=asset("Transcript.html");
            String nonce=UUID.randomUUID().toString();
            String html=template.substring(0,template.indexOf("<body>"))
                .replace("default-src 'none';","default-src 'none'; script-src 'nonce-"+nonce+"'; frame-src 'none';")
                + "<style>"+asset("client.css")+"</style><body>"
                + shell.replace("@@ICON@@",icon).replace("@@TRANSCRIPT@@",
                    template.substring(template.indexOf("<body>")+6,template.indexOf("</body>")))
                + "<script nonce=\""+nonce+"\">"+source+"</script></body></html>";
            web.loadDataWithBaseURL("https://local.myteam.invalid/",html,"text/html","UTF-8",null);
        } catch(IOException fail) { throw new IllegalStateException(fail); }
    }

    private void event(JSONObject data) {
        if(isDestroyed()) return;
        String kind=data.optString("t");
        if(transferring&&("chunk".equals(kind)||"paperBlock".equals(kind)||"paperProgress".equals(kind)))transferLease(true);
        web.evaluateJavascript("window.receive && receive(JSON.parse("+JSONObject.quote(data.toString())+"))",null);
    }
    @Override protected void onResume() {
        super.onResume();
        active=true;
        if(loaded) relay.start();
    }
    @Override protected void onPause() {
        active=false;
        if(loaded&&!transferring) relay.stop();
        super.onPause();
    }
    @Override protected void onDestroy(){
        synchronized(pending){for(LocalLibrary.Pending p:pending.values())p.close();pending.clear();}
        if(reader!=null)reader.dismiss();transferLease(false);relay.close(); web.destroy(); super.onDestroy(); }
    @Override public void onBackPressed() {
        web.evaluateJavascript("window.back && back()",v->{if(!"true".equals(v)) moveTaskToBack(true);});
    }
    private void scan() {
        if(checkSelfPermission(Manifest.permission.CAMERA)!=PackageManager.PERMISSION_GRANTED)
            requestPermissions(new String[]{Manifest.permission.CAMERA},10);
        else startActivityForResult(new Intent(this,Scanner.class),11);
    }
    @Override public void onRequestPermissionsResult(int id,String[] names,int[] grants) {
        super.onRequestPermissionsResult(id,names,grants);
        if(id==10 && grants.length>0 && grants[0]==PackageManager.PERMISSION_GRANTED) scan();
        else Toast.makeText(this,"也可以直接输入 8 位配对码。",Toast.LENGTH_LONG).show();
    }
    @Override protected void onSaveInstanceState(Bundle state) {
        state.putString("exporting",exporting);
        super.onSaveInstanceState(state);
    }
    @Override protected void onActivityResult(int id,int result,Intent data) {
        super.onActivityResult(id,result,data);
        if(id==12) {
            String key=exporting; exporting=null;
            if(result!=RESULT_OK||data==null||data.getData()==null||key==null)return;
            Uri dest=data.getData();
            new Thread(()->{
                try {
                    File body=downloads.body(key);
                    try(InputStream in=new FileInputStream(body);OutputStream out=getContentResolver().openOutputStream(dest,"wt")) {
                        if(out==null)throw new IOException();
                        LocalLibrary.copy(in,out,body.length());
                    }
                    notice("已另存到所选位置");
                } catch(Exception error){notice("另存失败，文件仍在已下载中。");}
            },"save-document").start();
            return;
        }
        if(id==11 && result==RESULT_OK && data!=null) relay.claim(data.getStringExtra("invite"));
    }

    private void notice(String value) {
        runOnUiThread(()->Toast.makeText(Main.this,value,Toast.LENGTH_SHORT).show());
    }
    final class Actions {
        @JavascriptInterface public void paperTransfer(boolean enabled) {
            runOnUiThread(()->{if(!isDestroyed())transferLease(enabled);});
        }
        @JavascriptInterface public void fetchPaper(String token,String number,String metadata) {
            runOnUiThread(()->directPDF(token,number,metadata));
        }
        @JavascriptInterface public void cancelPaper() {runOnUiThread(Main.this::cancelFetch);}

        @JavascriptInterface public String downloads() {
            JSONArray rows=new JSONArray();
            for(String info:downloads.entries())try { rows.put(new JSONObject(info)); } catch(JSONException ignored){}
            return rows.toString();
        }
        /**
         * A download goes to disk in pieces: beginFile, writeFile at any offset, finishFile.
         * The page never holds the whole file. finishFile checks size and SHA-256, then
         * swaps it in atomically; until then the previous version stays readable.
         */
        @JavascriptInterface public String beginFile(String info) {
            if(info==null||info.length()>16000)return "";
            try {
                JSONObject row=new JSONObject(info);
                LocalLibrary.Pending part=downloads.begin(row.getString("key"),row.getLong("size"));
                String handle=UUID.randomUUID().toString();
                synchronized(pending){
                    // One paper downloads at a time. A page reload must not leave files open.
                    while(pending.size()>=2){Iterator<LocalLibrary.Pending> it=pending.values().iterator();it.next().close();it.remove();}
                    pending.put(handle,part);
                }
                return handle;
            } catch(Exception e){return "";}
        }
        /** Returns the number of bytes written, or -1. */
        @JavascriptInterface public int writeFile(String handle,double offset,String encoded) {
            LocalLibrary.Pending part;
            synchronized(pending){part=pending.get(handle);}
            if(part==null||encoded==null||encoded.length()>4_000_000||offset!=Math.floor(offset))return -1;
            try {
                byte[] bytes=Channel.decode(encoded);
                part.write((long)offset,bytes,0,bytes.length);
                return bytes.length;
            } catch(Exception e){return -1;}
        }
        @JavascriptInterface public boolean finishFile(String handle,String info) {
            LocalLibrary.Pending part;
            synchronized(pending){part=pending.remove(handle);}
            if(part==null)return false;
            try {
                if(info==null||info.length()>16000)return false;
                JSONObject row=new JSONObject(info);
                if(!row.getString("key").equals(part.key)||row.getLong("size")!=part.size)return false;
                downloads.commit(part,info,row.has("sha256")?row.getString("sha256"):null);
                return true;
            } catch(Exception e){return false;}
            finally {part.close();}
        }
        @JavascriptInterface public void abortFile(String handle) {
            LocalLibrary.Pending part;
            synchronized(pending){part=pending.remove(handle);}
            if(part!=null)part.close();
        }
        /** Small files only (up to 16 MB, as before). Papers open in Java with openPaperAt. */
        @JavascriptInterface public String readFile(String key) {
            try {return Channel.encode(downloads.read(key));} catch(IOException error){return null;}
        }
        @JavascriptInterface public boolean removeFile(String key) {
            try {
                String hash=sha256(downloads.body(key));
                if(!downloads.remove(key))return false;
                OfflinePaper.clear(Main.this,hash);
                return true;
            } catch(Exception error){return false;}
        }
        @JavascriptInterface public void exportFile(String key,String filename) {
            runOnUiThread(()->{
                if(exporting!=null)return;
                String name=new File(filename).getName();
                String mime=android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(
                    name.substring(name.lastIndexOf('.')+1).toLowerCase(Locale.ROOT));
                exporting=key;
                try {
                    startActivityForResult(new Intent(Intent.ACTION_CREATE_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE).setType(mime==null?"application/octet-stream":mime)
                        .putExtra(Intent.EXTRA_TITLE,name),12);
                } catch(ActivityNotFoundException e){exporting=null;notice("找不到系统文件选择器");}
            });
        }
        @JavascriptInterface public void scanCode() { runOnUiThread(Main.this::scan); }
        @JavascriptInterface public void claim(String code) { runOnUiThread(()->relay.claim(code)); }
        @JavascriptInterface public void forget() {
            runOnUiThread(()->new AlertDialog.Builder(Main.this).setTitle("清除此手机上的配对？")
                .setMessage("将同时移除 Myteam 内的本地下载，不影响 Mac 原件或已另存的文件。下次需要重新扫码。要撤销设备授权，请在 Mac 的配对列表中移除本机。")
                .setNegativeButton("取消",null).setPositiveButton("清除",(d,i)->{
                    transferLease(false);
                    if(!downloads.clear()){notice("清理本地下载失败，请重试");return;}
                    if(reader!=null)reader.dismiss();
                    OfflinePaper.clear(Main.this,null);clearCache();
                    getSharedPreferences("paper-notes",MODE_PRIVATE).edit().clear().apply();
                    relay.forget();recreate();
                }).show());
        }
        @JavascriptInterface public void send(String data) {
            try {
                JSONObject packet=new JSONObject(data);
                if(packet.getString("t").matches("hello|history|task|retry|answer|dismissAsk|library|document|translatePaper|translationStatus|upload|media|paperAnswer|cancelDocument|devices|requestDisplay|providers|switchTeam|tokenUsage|screen|closeScreen|translateText"))
                    runOnUiThread(()->{ if(active || (transferring && ("cancelDocument".equals(packet.optString("t")) || "paperAnswer".equals(packet.optString("t")) ||
                        ("document".equals(packet.optString("t")) && packet.optString("ev").startsWith("paper-"))))) relay.send(packet); else event(Relay.obj("t","sendFailed","id",packet.optString("id"))); });
            } catch(JSONException ignored) {}
        }
        @JavascriptInterface public String uuid() { return UUID.randomUUID().toString(); }
        /** Small UTF-8 texts the library keeps between launches: the catalog and 解读 already read. */
        @JavascriptInterface public boolean cacheText(String name,String text) {
            if(name==null||text==null||name.length()>200||text.length()>4_000_000)return false;
            try {
                File dir=new File(getFilesDir(),"web-cache");
                if(!dir.isDirectory()&&!dir.mkdirs())return false;
                File target=cacheFile(name),tmp=new File(target.getPath()+".part");
                try(FileOutputStream out=new FileOutputStream(tmp)){out.write(text.getBytes(UTF_8));out.getFD().sync();}
                return tmp.renameTo(target);
            } catch(Exception e){return false;}
        }
        @JavascriptInterface public String cachedText(String name) {
            try { return new String(java.nio.file.Files.readAllBytes(cacheFile(name).toPath()),UTF_8); }
            catch(Exception e){return null;}
        }
        @JavascriptInterface public void copy(String text) {
            runOnUiThread(()->getSystemService(ClipboardManager.class).setPrimaryClip(ClipData.newPlainText("Myteam",text)));
        }
        @JavascriptInterface public void link(String url) {
            if(!url.matches("https?://.+")) return;
            runOnUiThread(()->{
                try { startActivity(new Intent(Intent.ACTION_VIEW,Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE)); }
                catch(ActivityNotFoundException e) { Toast.makeText(Main.this,"没有可用的浏览器",Toast.LENGTH_SHORT).show(); }
            });
        }
        @JavascriptInterface public void pdf(String text) {
            if(text.length()>23000000)return;
            try {
                File file=File.createTempFile("paper-",".pdf",getCacheDir());
                try {
                    try(FileOutputStream stream=new FileOutputStream(file)){stream.write(Channel.decode(text));}
                    showPaper(file,"PDF",null,-1,"");
                } finally {file.delete();}
            }catch(Exception e){notice("PDF 无法打开");}
        }
        @JavascriptInterface public void openPaper(String key,String title) {
            openPaperAt(key,title,-1,"全文翻译");
        }
        @JavascriptInterface public void translationState(String key,String message,boolean done) {
            runOnUiThread(()->{if(reader!=null&&reader.isShowing()&&key.equals(readerKey)) {
                reader.progress(message,done);
                if(!message.isEmpty()&&!done)Toast.makeText(Main.this,message,Toast.LENGTH_SHORT).show();
            }});
        }
        @JavascriptInterface public void openPaperAt(String key,String title,int index,String mode) {
            try { showPaper(downloads.body(key),title,key,index,mode); }catch(Exception e){notice("本地文件无法读取，请重新下载");}
        }
        @JavascriptInterface public void guideError(String id,String text) {
            runOnUiThread(()->{if(reader!=null)reader.failStudy(id,text);});
        }
        @JavascriptInterface public void guideReply(String id,String text) {
            runOnUiThread(()->{if(reader!=null)reader.reply(id,text);});
        }
        @JavascriptInterface public void guideDraft(String id,String text) {
            runOnUiThread(()->{if(reader!=null)reader.draft(id,text);});
        }
        /** The page tracks a paper's 解读 (it outlives the reader). Kept per key for the reader that opens next. */
        @JavascriptInterface public void readerPaper(String key,String state) {
            if(key==null||state==null||state.length()>4000)return;
            runOnUiThread(()->{
                paperStates.put(key,state);
                if(reader!=null&&reader.isShowing()&&key.equals(readerKey))reader.paperState(state);
            });
        }
    }

    private File cacheFile(String name) throws Exception {
        byte[] digest=java.security.MessageDigest.getInstance("SHA-256").digest(name.getBytes(UTF_8));
        return new File(new File(getFilesDir(),"web-cache"),Base64.getUrlEncoder().withoutPadding().encodeToString(digest));
    }
    private void clearCache() {
        File[] files=new File(getFilesDir(),"web-cache").listFiles();
        if(files!=null)for(File f:files)f.delete();
    }
    private String readerKey;
    private final java.util.Map<String,String> paperStates=new java.util.HashMap<>();
    private final Map<String,LocalLibrary.Pending> pending=new LinkedHashMap<>();
    private final Map<String,String> hashes=new HashMap<>();
    /** Pages are read with pdfium from memory: tap-to-translate and offline translation stay off above this. */
    static final int IN_MEMORY=48*1024*1024;
    /** Standard Base64 SHA-256, the offline-translation cache key. Bodies never change, so it is kept per file. */
    private String sha256(File file) throws Exception {
        String id=file.getName()+":"+file.length();
        synchronized(hashes){String known=hashes.get(id);if(known!=null)return known;}
        java.security.MessageDigest digest=java.security.MessageDigest.getInstance("SHA-256");
        try(InputStream in=new FileInputStream(file)){
            byte[] buf=new byte[262144];
            for(int n;(n=in.read(buf))!=-1;)digest.update(buf,0,n);
        }
        String hash=Channel.encode(digest.digest());
        synchronized(hashes){hashes.put(id,hash);}
        return hash;
    }
    /** The reader renders straight from the stored file; a 200 MB paper is never copied or loaded whole. */
    private void showPaper(File file,String title,String key,int initialPage,String mode) throws Exception {
        String hash=sha256(file);
        byte[] bytes=file.length()<=IN_MEMORY?java.nio.file.Files.readAllBytes(file.toPath()):null;
        {
            ParcelFileDescriptor fd=ParcelFileDescriptor.open(file,ParcelFileDescriptor.MODE_READ_ONLY);
            PdfRenderer renderer;
            try { renderer=new PdfRenderer(fd); }catch(Exception failed){fd.close();throw failed;}
            runOnUiThread(()->{
                if(!active||isDestroyed()||renderer.getPageCount()==0){renderer.close();return;}
                float[] position=initialPage>=0&&reader!=null&&reader.isShowing()?reader.readingPosition():null;
                if(reader!=null&&reader.isShowing())reader.dismiss();
                readerKey=key;
                PaperReader.Translate translate=key==null?null:(choice,index)->{
                    JSONObject req=Relay.obj("key",key,"mode",choice,"page",index);
                    web.evaluateJavascript("window.readerTranslate?.(JSON.parse("+JSONObject.quote(req.toString())+"))",null);
                };
                reader=new PaperReader(this,renderer,title,hash,initialPage,mode,bytes,translate,(id,page,study,question,text,picture)->{
                    JSONObject request=Relay.obj("id",id,"key",key,"study",study,"page",page,"title",title,"question",question,"excerpt",text,"picture",picture);
                    web.evaluateJavascript("window.readerGuide?.(JSON.parse("+JSONObject.quote(request.toString())+"))",null);
                });
                String state=key==null?null:paperStates.get(key);
                if(state!=null)reader.paperState(state);
                reader.continueAt(position);
                reader.show();
            });
        }
    }
}
