package sale.myteam.android;

import android.app.*;
import android.content.Context;
import android.graphics.*;
import android.graphics.pdf.PdfRenderer;
import android.os.*;
import org.json.*;
import java.util.*;
import java.io.*;
import java.nio.file.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicReference;

/** Exercises the production reader with an explicitly supplied PDF, with a fresh cache. */
public final class ReaderProbe extends Instrumentation {
    private boolean retain,queueTest;
    private int backgroundPages;
    public void onCreate(Bundle args){
        super.onCreate(args);
        retain="true".equals(args.getString("retain"));
        queueTest="true".equals(args.getString("queueTest"));
        backgroundPages=Integer.parseInt(args.getString("backgroundPages","0"));
        start();
    }
    public void onStart(){
        Bundle stats=new Bundle();
        try{
            Context ctx=getTargetContext();
            File root=ctx.getExternalFilesDir(null);
            File file=new File(root,"myteam-qa-sample.pdf");
            byte[] pdf=Files.readAllBytes(file.toPath());
            int pages;
            try(PdfRenderer reader=new PdfRenderer(ParcelFileDescriptor.open(file,ParcelFileDescriptor.MODE_READ_ONLY))){
                pages=reader.getPageCount();
            }
            stats.putInt("pages",pages);
            CountDownLatch done=new CountDownLatch(1);
            AtomicReference<String> msg=new AtomicReference<>();
            AtomicReference<PocketPage> output=new AtomicReference<>();
            OfflinePaper[] worker=new OfflinePaper[1];
            // A previous interrupted instrumentation run may leave only QA pages.
            File[] abandoned=new File(ctx.getCacheDir(),"translated-v2").listFiles();
            if(abandoned!=null)for(File dir:abandoned){
                if(!dir.getName().matches("qa-[a-f0-9-]{36}"))continue;
                File[] items=dir.listFiles();
                if(items!=null)for(File item:items)if(item.getName().matches("[0-9]+[.]json([.]part)?"))item.delete();
                dir.delete();
            }
            if(retain||queueTest||backgroundPages>0){
                ActivityMonitor monitor=addMonitor(Main.class.getName(),null,false);
                ctx.startActivity(new android.content.Intent(ctx,Main.class).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK));
                if(waitForMonitorWithTimeout(monitor,30000)==null)throw new IOException("Open Myteam in the foreground to test translation");
                waitForIdleSync();
            }
            if(queueTest){
                checkQueue(ctx,pdf,pages,stats);
                finish(Activity.RESULT_OK,stats);
                return;
            }
            if(backgroundPages>0){
                if(backgroundPages<2||backgroundPages>pages)throw new IOException("invalid page count");
                checkBackground(ctx,pdf,stats);
                finish(Activity.RESULT_OK,stats);
                return;
            }
            String key="qa-"+java.util.UUID.randomUUID();
            File dir=new File(ctx.getCacheDir(),"translated-v2/"+key);
            CountDownLatch first=new CountDownLatch(1);
            long start=SystemClock.elapsedRealtime();
            try{
                OfflinePaper.Listener listener=(n,page,status)->{
                        if(n==1&&page!=null){
                            if(output.get()==null)stats.putLong("firstDisplayMs",SystemClock.elapsedRealtime()-start);
                            output.set(page);first.countDown();
                        }
                        if(status!=null&&!worker[0].running){msg.set(status);done.countDown();}
                    };
                runOnMainSync(()->{
                    worker[0]=OfflinePaper.attach(ctx,key,pdf,listener);
                    worker[0].start(1,pages,true,false);
                });
                if(retain&&pages>=3&&first.await(90,TimeUnit.SECONDS)){
                    runOnMainSync(()->worker[0].dispose());
                    long detach=SystemClock.elapsedRealtime();
                    while(!worker[0].cached(2)&&SystemClock.elapsedRealtime()-detach<60000)Thread.sleep(150);
                    stats.putBoolean("cachedWhileClosed",worker[0].cached(2));
                    runOnMainSync(()->stats.putBoolean("sameJob",worker[0]==OfflinePaper.attach(ctx,key,pdf,listener)));
                }
                if(!done.await(1500,TimeUnit.SECONDS))throw new IOException("timeout");
                stats.putString("status",msg.get());
                long end=SystemClock.elapsedRealtime();
                stats.putLong("totalMs",end-start);
                PocketPage view=new OfflinePaper(ctx,key,pdf,(n,p,s)->{}).load(1);
                stats.putLong("reloadMs",SystemClock.elapsedRealtime()-end);
                // Closing on the first batch intentionally detaches before the page
                // finishes. Compare the reloaded page against the source blocks.
                if(view==null||output.get()==null||view.size()==0||view.size()<output.get().size())
                    throw new IOException("lost translated blocks after reload");
                stats.putInt("lastVisibleBlocks",output.get().size());
                int count=PocketPage.extract(pdf,1).size();
                stats.putString("display",view.size()+"/"+count);
                if(view.size()>count)throw new IOException("extra page blocks");
                try(PdfRenderer reader=new PdfRenderer(ParcelFileDescriptor.open(file,ParcelFileDescriptor.MODE_READ_ONLY));
                    PdfRenderer.Page page=reader.openPage(1)){
                    Bitmap image=Bitmap.createBitmap(page.getWidth()*2,page.getHeight()*2,Bitmap.Config.ARGB_8888);
                    image.eraseColor(Color.WHITE);
                    page.render(image,null,null,PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY);
                    Canvas c=new Canvas(image);c.scale(2,2);view.draw(c);
                    try(FileOutputStream out=new FileOutputStream(new File(root,"myteam-qa-result.png"))){
                        if(!image.compress(Bitmap.CompressFormat.PNG,100,out))throw new IOException("PNG");
                    }
                }
                int blocks=0,drawn=0,preserved=0,total=0;JSONArray audit=new JSONArray();
                for(int i=0;i<pages;i++){
                    List<PocketPage.Block> rows=PocketPage.extract(pdf,i);
                    if(rows.isEmpty())continue;
                    PocketPage rendered=worker[0].load(i);
                    if(rendered==null)throw new IOException("missing page "+(i+1));
                    JSONArray words=new JSONArray(new String(Files.readAllBytes(new File(dir,i+".json").toPath()),"UTF-8"));
                    if(words.length()!=rows.size())throw new IOException("missing blocks");
                    blocks+=rows.size();drawn+=rendered.size();
                    for(int j=0;j<rows.size();j++){
                        String text=words.getString(j),source=rows.get(j).text;
                        for(String term:PaperTerms.names(source)){
                            total++;
                            if(text.contains(term))preserved++;
                        }
                        audit.put(new JSONObject().put("page",i+1).put("source",source).put("translation",text));
                    }
                }
                stats.putString("blocks",drawn+"/"+blocks);stats.putString("terms",preserved+"/"+total);
                if(retain){
                    String sha=Base64.getEncoder().encodeToString(java.security.MessageDigest.getInstance("SHA-256").digest(pdf));
                    File cache=new File(ctx.getCacheDir(),"translated-v2/"+sha.replace('/','_'));
                    cache.mkdirs();
                    int saved=0;
                    for(int n=0;n<pages;n++){
                        File from=new File(dir,n+".json"),to=new File(cache,n+".json");
                        if(from.isFile()&&!to.exists()){
                            Files.move(from.toPath(),to.toPath());saved++;
                        }
                    }
                    stats.putInt("newCachePages",saved);
                }
                Files.write(new File(root,"myteam-qa-audit.json").toPath(),audit.toString().getBytes("UTF-8"));
            }finally{
                runOnMainSync(()->{if(worker[0]!=null)worker[0].dispose();});
                File[] files=dir.listFiles();if(files!=null)for(File item:files)item.delete();dir.delete();
            }
            finish(Activity.RESULT_OK,stats);
        }catch(Throwable e){stats.putString("error",android.util.Log.getStackTraceString(e));finish(Activity.RESULT_CANCELED,stats);}
    }

    // Exercise two different paper keys, repeated taps, reader reattachment
    // and service shutdown. Use temporary keys, never the library's cache.
    private void checkQueue(Context ctx,byte[] pdf,int pages,Bundle stats)throws Exception{
        String[] keys={"qa-"+UUID.randomUUID(),"qa-"+UUID.randomUUID()};
        OfflinePaper[] jobs=new OfflinePaper[2];
        CountDownLatch stopped=new CountDownLatch(2);
        OfflinePaper.Listener[] listeners=new OfflinePaper.Listener[2];
        for(int i=0;i<2;i++){
            final int slot=i;
            listeners[i]=(n,page,status)->{
                if(status!=null&&!jobs[slot].running)stopped.countDown();
            };
        }
        runOnMainSync(()->{
            jobs[0]=OfflinePaper.attach(ctx,keys[0],pdf,listeners[0]);
            jobs[0].start(1,pages,true,false);
        });
        try{
            Thread.sleep(1800);
            runOnMainSync(()->{
                jobs[0].dispose();
                OfflinePaper same=OfflinePaper.attach(ctx,keys[0],pdf,listeners[0]);
                stats.putBoolean("singleJob",same==jobs[0]&&same.running);
                same.start(1,pages,true,false);
                jobs[1]=OfflinePaper.attach(ctx,keys[1],pdf,listeners[1]);
                jobs[1].start(1,pages,true,false);
                stats.putBoolean("bothQueued",jobs[0].running&&jobs[1].running);
            });
            Thread.sleep(3200);
            for(ActivityManager.RunningServiceInfo svc:ctx.getSystemService(ActivityManager.class).getRunningServices(20)){
                if(svc.service.getClassName().equals(TranslationService.class.getName()))stats.putBoolean("foreground",svc.foreground);
            }
        }finally{
            runOnMainSync(()->{for(OfflinePaper job:jobs)if(job!=null)job.cancel();});
            if(!stopped.await(30,TimeUnit.SECONDS))throw new IOException("queue failed to stop");
            Thread.sleep(1000);
            runOnMainSync(()->stats.putBoolean("queueEmpty",!OfflinePaper.hasJobs()));
            for(String key:keys){
                File dir=new File(ctx.getCacheDir(),"translated-v2/"+key);
                File[] files=dir.listFiles();
                if(files!=null)for(File item:files)item.delete();
                dir.delete();
            }
        }
        for(String name:new String[]{"singleJob","bothQueued","foreground","queueEmpty"})
            if(!stats.getBoolean(name))throw new IOException("queue check failed: "+name);
    }

    // Keep this probe independent of the production cache and of the reader UI.
    private void checkBackground(Context ctx,byte[] pdf,Bundle stats)throws Exception{
        String key="qa-"+UUID.randomUUID();
        File dir=new File(ctx.getCacheDir(),"translated-v2/"+key);
        CountDownLatch done=new CountDownLatch(1);
        OfflinePaper[] job=new OfflinePaper[1];
        long start=SystemClock.elapsedRealtime();
        PowerManager power=ctx.getSystemService(PowerManager.class);
        KeyguardManager guard=ctx.getSystemService(KeyguardManager.class);
        try{
            runOnMainSync(()->{
                job[0]=OfflinePaper.attach(ctx,key,pdf,(index,page,status)->{
                    if(!job[0].running)done.countDown();
                });
                job[0].start(0,backgroundPages,true,false);
            });
            int completed=0;
            while(true){
                boolean finished=done.await(750,TimeUnit.MILLISECONDS);
                long elapsed=SystemClock.elapsedRealtime()-start;
                while(completed<backgroundPages&&job[0].cached(completed)){
                    PocketPage view=job[0].load(completed);
                    int expected=PocketPage.extract(pdf,completed).size();
                    if(view==null||view.size()!=expected)break;
                    completed++;
                    ActivityManager.RunningAppProcessInfo info=new ActivityManager.RunningAppProcessInfo();
                    ActivityManager.getMyMemoryState(info);
                    android.util.Log.i("MTCheck","complete="+completed+" drawn="+expected+" elapsedMs="+elapsed+
                        " interactive="+power.isInteractive()+" locked="+guard.isKeyguardLocked()+" importance="+info.importance);
                }
                if(finished)break;
                if(elapsed>backgroundPages*60000L+90000)throw new IOException("background translation timeout");
            }
            stats.putInt("completePages",completed);
            if(completed!=backgroundPages)throw new IOException("incomplete translated pages");
        }finally{
            runOnMainSync(()->job[0].cancel());
            if(done.await(20,TimeUnit.SECONDS)){
                File[] files=dir.listFiles();
                if(files!=null)for(File item:files)item.delete();
                dir.delete();
            }
        }
    }
}
