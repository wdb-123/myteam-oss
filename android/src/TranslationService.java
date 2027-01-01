package sale.myteam.android;

import android.app.*;
import android.content.*;
import android.os.*;

/** Keep explicitly started full translations alive independently of the PDF dialog. */
public final class TranslationService extends Service {
    private static final String CHANNEL="paper-translation";
    private static TranslationService instance;
    // Only live work renews this timeout. A stalled engine cannot keep the CPU awake indefinitely.
    private static final long HOLD_MS=5*60_000L;
    private PowerManager.WakeLock wake;
    private long renewed;
    private void keepWorking(){
        long now=SystemClock.elapsedRealtime();
        if(wake==null){
            wake=getSystemService(PowerManager.class).newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,"Myteam:Translation");
            wake.setReferenceCounted(false);
        }
        if(!wake.isHeld()||now-renewed>=HOLD_MS/2){
            wake.acquire(HOLD_MS);
            renewed=now;
        }
    }
    static void progress(String message){
        if(instance==null)return;
        instance.keepWorking();
        instance.getSystemService(NotificationManager.class).notify(19,instance.note(message));
    }
    private Notification note(String text){
        PendingIntent open=PendingIntent.getActivity(this,0,new Intent(this,Main.class)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP|Intent.FLAG_ACTIVITY_CLEAR_TOP),PendingIntent.FLAG_IMMUTABLE);
        PendingIntent pause=PendingIntent.getService(this,1,new Intent(this,TranslationService.class)
            .setAction("pause"),PendingIntent.FLAG_IMMUTABLE);
        return new Notification.Builder(this,CHANNEL).setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("Myteam · 本机翻译").setContentText(text).setContentIntent(open)
            .setOnlyAlertOnce(true).setOngoing(true).addAction(new Notification.Action.Builder(
            android.R.drawable.ic_media_pause,"暂停",pause).build()).build();
    }
    @Override public void onCreate(){
        super.onCreate();
        getSystemService(NotificationManager.class).createNotificationChannel(
            new NotificationChannel(CHANNEL,"论文翻译",NotificationManager.IMPORTANCE_LOW));
    }
    @Override public int onStartCommand(Intent intent,int flags,int id){
        if(intent!=null&&"pause".equals(intent.getAction()))OfflinePaper.pauseAll();
        if(!OfflinePaper.hasJobs())stopSelf(id);
        else if(instance==null){
            try{
                startForeground(19,note("正在准备翻译"));
                keepWorking();
                instance=this;
            }catch(IllegalStateException|SecurityException e){
                android.util.Log.w(HyEngine.TAG,"Cannot promote translation service",e);
                stopSelf(id);
            }
        }
        return START_NOT_STICKY;
    }
    @Override public void onDestroy(){
        if(instance==this)instance=null;
        if(wake!=null&&wake.isHeld())wake.release();
        super.onDestroy();
    }
    @Override public void onTimeout(int id,int type){OfflinePaper.pauseAll();stopSelf();}
    @Override public IBinder onBind(Intent i){return null;}
}
