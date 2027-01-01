package sale.myteam.android;

import android.content.*;
import android.util.Log;
import android.os.*;
import org.json.*;
import java.io.*;
import java.nio.file.*;
import java.security.MessageDigest;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicBoolean;
import javax.net.ssl.HttpsURLConnection;
import java.net.URL;
import static java.nio.charset.StandardCharsets.UTF_8;

/** One execution queue for the process. No paper text crosses the network. */
final class OfflinePaper {
    private static final String LEGACY="Hy-MT2-1.8B-1.25Bit.gguf";
    private final boolean fast;
    private final String SOURCE,HASH;
    private final long SIZE;
    private final Context context;
    private final String key;
    private static final Map<String,OfflinePaper> jobs=new LinkedHashMap<>();
    static boolean hasJobs(){return !jobs.isEmpty();}
    static void pauseAll(){for(OfflinePaper job:jobs.values())job.cancel();}
    static OfflinePaper attach(Context ctx,String hash,byte[] bytes,Listener listener){
        OfflinePaper job=jobs.get(hash);
        if(job==null)return new OfflinePaper(ctx,hash,bytes,listener);
        job.listener=listener;job.disposed=false;
        return job;
    }
    private static final String LEGACY_HASH="cc497fe8f033b52b3b8b00a7669e9661435432f9d4cd43f7ed24400c01507a93";
    private static final long LEGACY_SIZE=461860800L;
    private static final ExecutorService queue=Executors.newSingleThreadExecutor();
    private final Handler ui=new Handler(Looper.getMainLooper());
    private final AtomicBoolean stop=new AtomicBoolean();
    private final File model,imported,cache;
    private final byte[] bytes;
    private Listener listener;
    private boolean full;
    private volatile int requested;
    private final Set<Integer> complete=new HashSet<>();
    private boolean disposed;
    boolean running;
    interface Listener {
        void update(int index,PocketPage page,String progress);
    }
    OfflinePaper(Context ctx,String hash,byte[] bytes,Listener listener) {
        this.listener=listener;this.bytes=bytes;
        context=ctx.getApplicationContext();key=hash;
        fast=HyEngine.supported();
        String MODEL=fast?HyEngine.FILE:LEGACY;
        SOURCE="https://modelscope.cn/models/AngelSlim/"+(fast?"Hy-MT3":"Hy-MT2")+"-1.8B-1.25Bit-GGUF/resolve/master/"+MODEL;
        SIZE=fast?HyEngine.SIZE:LEGACY_SIZE;HASH=fast?HyEngine.HASH:LEGACY_HASH;
        model=new File(ctx.getNoBackupFilesDir(),MODEL);
        File folder=ctx.getExternalFilesDir(null);
        imported=folder==null?null:new File(folder,MODEL);
        cache=new File(ctx.getCacheDir(),"translated-v2/"+hash.replace('/','_'));
    }
    static boolean available(){
        try{return PocketMT.supported();}catch(LinkageError err){return false;}
    }
    boolean ready(){return model.length()==SIZE || (imported!=null && imported.length()==SIZE);}
    boolean cached(int n){return new File(cache,n+".json").isFile();}
    static void clear(Context context,String hash){
        queue.execute(()->{
            for(String version:new String[]{"translated-v1","translated-v2"}){
            File dir=new File(context.getCacheDir(),version);
            File[] rows=hash==null?dir.listFiles():new File[]{new File(dir,hash.replace('/','_'))};
            if(rows!=null)for(File row:rows){
                File[] pages=row.listFiles();
                if(pages!=null)for(File file:pages)file.delete();
                row.delete();
            }
            }
        });
    }
    void removeModel(){
        if(!running&&!hasJobs()){HyEngine.prepared(context).delete();model.delete();if(imported!=null)imported.delete();}
    }
    PocketPage load(int n){
        JSONArray words=read(new File(cache,n+".json"));
        if(words.length()==0)return null;
        return new PocketPage(PocketPage.extract(bytes,n),words);
    }
    void prioritize(int n){requested=n;}
    void cancel(){stop.set(true);}
    void dispose(){disposed=true;listener=null;if(!full)cancel();}
    private void check()throws InterruptedIOException {if(stop.get())throw new InterruptedIOException();}
    private void status(String value){ui.post(()->{
            if(full)TranslationService.progress(value);
            if(!disposed)listener.update(-1,null,value);
        });}
    private void install(boolean allowDownload)throws Exception {
        if(model.length()==SIZE)return;
        File tmp=new File(model.getPath()+".part");
        HttpsURLConnection http=null;
        boolean fromUSB=imported!=null&&imported.length()==SIZE;
        try {
            InputStream input;
            if(fromUSB)input=new FileInputStream(imported);
            else{
                if(!allowDownload)throw new IOException("模型尚未安装");
                http=(HttpsURLConnection)new URL(SOURCE).openConnection();
                http.setConnectTimeout(12000);http.setReadTimeout(20000);
                if(http.getResponseCode()!=200)throw new IOException("ModelScope 暂时无法下载");
                input=http.getInputStream();
            }
            MessageDigest digest=MessageDigest.getInstance("SHA-256");
            try(InputStream in=input;FileOutputStream out=new FileOutputStream(tmp)){
                byte[] buf=new byte[131072];
                int n,last=-1;
                long length=0;
                while((n=in.read(buf))!=-1){
                    check();length+=n;
                    if(length>SIZE)throw new IOException("权重文件大小不符");
                    digest.update(buf,0,n);out.write(buf,0,n);
                    int percent=(int)(length*100/SIZE);
                    if(percent!=last){last=percent;status((fromUSB?"校验本机模型 ":"从 ModelScope 下载 ")+percent+"%");}
                }
                StringBuilder hash=new StringBuilder();
                for(byte b:digest.digest())hash.append(String.format(Locale.ROOT,"%02x",b&255));
                if(length!=SIZE||!HASH.contentEquals(hash))throw new IOException("模型文件校验失败，请重新下载");
                out.getFD().sync();
            }
            Files.move(tmp.toPath(),model.toPath(),StandardCopyOption.ATOMIC_MOVE,StandardCopyOption.REPLACE_EXISTING);
            if(fromUSB)imported.delete();
        } finally {
            if(http!=null)http.disconnect();
            tmp.delete();
        }
    }
    void start(int first,int count,boolean all,boolean allowDownload){
        if(running||disposed||jobs.containsKey(key)||first<0||first>=count)return;
        full=all;
        if(all){
            jobs.put(key,this);
            // The reader is visible when a user starts translation. Promote the
            // service in onStartCommand, without a second foreground deadline
            // when Android refuses promotion or another PDF joins the queue.
            try{if(jobs.size()==1)context.startService(new Intent(context,TranslationService.class));}
            catch(RuntimeException ex){Log.w(HyEngine.TAG,"Foreground notification unavailable",ex);}
        }
        running=true;stop.set(false);requested=first;complete.clear();
        queue.execute(()->{
            closeSpare(true);
            PocketMT engine=null;HyEngine accelerated=null;
            int original=0;long start=SystemClock.elapsedRealtime();
            String message="本机翻译已完成";
            int skipped=0;
            try {
                cache.mkdirs();
                int cursor=first;
                do {
                    check();
                    int n=all&&!complete.contains(requested)?requested:cursor;
                    while(complete.contains(n))n=(n+1)%count;
                    cursor=(n+1)%count;
                    List<PocketPage.Block> blocks=PocketPage.extract(bytes,n);
                    File file=new File(cache,n+".json");
                    JSONArray words=read(file);
                    if(blocks.isEmpty())skipped++;
                    if(words.length()>blocks.size())words=new JSONArray();
                    if(words.length()>0)display(n,blocks,words);
                    while(words.length()<blocks.size()){
                        int i=words.length();
                        check();
                        if(engine==null&&accelerated==null){
                            install(allowDownload);check();status("正在准备手机模型…");
                            if(fast)accelerated=new HyEngine(context,model,stop);
                            else engine=new PocketMT(model);
                        }
                        String backend=accelerated!=null?accelerated.backend():"CPU";
                        int batch=accelerated==null?1:Math.min(13,blocks.size()-i);
                        status(backend+" · 第 "+(n+1)+"/"+count+" 页 · 已完成 "+complete.size()+" 页");
                        String[] translated;
                        if(accelerated!=null)translated=accelerated.translate(blocks,i,batch,stop);
                        else translated=new String[]{PaperTerms.restore(blocks.get(i).text,engine.translate(blocks.get(i).text,stop))};
                        check();
                        for(int k=0;k<translated.length;k++){
                            // Links and symbol rows keep the original; the model only garbles them.
                            boolean literal=PaperTerms.literal(blocks.get(i+k).text);
                            String text=literal?"":translated[k];
                            if(text.isEmpty()&&!literal)original++;
                            words.put(text);
                        }
                        save(file,words);
                        if(requested==n)display(n,blocks,words);
                        if(all&&requested!=n&&!complete.contains(requested))break;
                    }
                    if(words.length()==blocks.size()){
                        complete.add(n);
                        Log.i(HyEngine.TAG,"page="+(n+1)+"/"+count+" blocks="+blocks.size()+" original="+original+
                            " elapsedMs="+(SystemClock.elapsedRealtime()-start));
                    }
                }while(all&&complete.size()<count);
                if(skipped>0)message=all?"完成，"+skipped+" 页无可提取正文，保留原页":"本页没有可翻译的文字层";
                if(original>0)message="翻译完成，"+original+" 段未通过检查，保留原文";
            }catch(InterruptedIOException ex){message=stop.get()?"已暂停，译文已缓存":"下载超时，请重试";}
            catch(Exception|LinkageError err){Log.e(HyEngine.TAG,"translation failed",err);message=err instanceof IOException&&err.getMessage()!=null?err.getMessage():"翻译未完成，请重试";}
            finally{
                if(engine!=null)engine.close();
                if(accelerated!=null)accelerated.close();
                final String end=message;
                ui.post(()->{
                    running=false;
                    if(full){
                        jobs.remove(key,this);
                        if(jobs.isEmpty())context.stopService(new Intent(context,TranslationService.class));
                    }
                    if(!disposed)listener.update(-1,null,end);
                });
            }
        });
    }
    // ---- One block, for tap-to-translate ----
    interface Done{void done(String text,String error);}
    /** A model kept warm between taps on the shared queue, closed after a minute and a half idle. */
    private static HyEngine spareFast;
    private static PocketMT spareCpu;
    private static long spareUntil;
    private static void closeSpare(boolean force){
        if(!force&&SystemClock.uptimeMillis()<spareUntil)return;
        if(spareFast!=null){spareFast.close();spareFast=null;}
        if(spareCpu!=null){spareCpu.close();spareCpu=null;}
    }
    /** Block i of page n, from the page's translation if there is one, else translated alone and cached.
     *  Never downloads the model: without it the caller falls back to the Mac. */
    void translateOne(int n,String text,Done done){
        AtomicBoolean halt=new AtomicBoolean();
        queue.execute(()->{
            String out="",error=null;
            try{
                // The page may already be translated. Its blocks are grouped a little more loosely
                // than taps, so match by text, not by index.
                JSONArray page=words(n);
                if(page.length()>0){
                    List<PocketPage.Block> rows=PocketPage.extract(bytes,n);
                    for(int k=0;k<rows.size()&&k<page.length();k++)
                        if(rows.get(k).text.equals(text)&&!page.optString(k).isEmpty()){out=PaperTerms.tidy(text,page.optString(k));break;}
                }
                File file=new File(cache,"taps.json");
                JSONObject taps=object(file);
                String id=digest(text);
                if(out.isEmpty())out=taps.optString(id,"");
                if(out.isEmpty()){
                    if(!ready())throw new FileNotFoundException("手机离线模型未下载");
                    install(false);
                    String raw;
                    if(fast){
                        if(spareFast==null)spareFast=new HyEngine(context,model,halt);
                        raw=spareFast.translate(Collections.singletonList(new PocketPage.Block(new android.graphics.RectF(),text,10)),0,1,halt)[0];
                    }else{
                        if(spareCpu==null)spareCpu=new PocketMT(model);
                        raw=PaperTerms.restore(text,spareCpu.translate(text,halt));
                    }
                    out=PaperTerms.tidy(text,raw);
                    if(out.isEmpty())throw new IOException("这段没有译出，保留原文");
                    cache.mkdirs();
                    taps.put(id,out);
                    if(taps.length()>400)taps.remove(taps.keys().next());
                    write(file,taps.toString());
                }
            }catch(FileNotFoundException missing){error="model";}
            catch(Exception|LinkageError err){Log.e(HyEngine.TAG,"block translation failed",err);error=err.getMessage()==null?"翻译未完成":err.getMessage();closeSpare(true);}
            spareUntil=SystemClock.uptimeMillis()+90000;
            ui.postDelayed(()->queue.execute(()->closeSpare(false)),91000);
            final String result=out,problem=error;
            ui.post(()->done.done(result,problem));
        });
    }
    private JSONArray words(int n){return read(new File(cache,n+".json"));}
    private static JSONObject object(File file){
        try {return new JSONObject(new String(Files.readAllBytes(file.toPath()),UTF_8));}
        catch(Exception e){return new JSONObject();}
    }
    static String digest(String text){
        try{
            StringBuilder hex=new StringBuilder();
            for(byte b:MessageDigest.getInstance("SHA-256").digest(text.getBytes(UTF_8)))hex.append(String.format(Locale.ROOT,"%02x",b&255));
            return hex.substring(0,24);
        }catch(Exception e){return Integer.toHexString(text.hashCode());}
    }
    private void display(int n,List<PocketPage.Block> blocks,JSONArray words){
        PocketPage page=new PocketPage(blocks,words);
        ui.post(()->{if(!disposed)listener.update(n,page,null);});
    }
    private static JSONArray read(File file){
        try {return new JSONArray(new String(Files.readAllBytes(file.toPath()),UTF_8));}
        catch(Exception e){return new JSONArray();}
    }
    private static void save(File file,JSONArray words)throws IOException {write(file,words.toString());}
    private static void write(File file,String data)throws IOException {
        File temp=new File(file.getPath()+".part");
        try{
            Files.write(temp.toPath(),data.getBytes(UTF_8));
            Files.move(temp.toPath(),file.toPath(),StandardCopyOption.ATOMIC_MOVE,StandardCopyOption.REPLACE_EXISTING);
        }finally{temp.delete();}
    }
}
