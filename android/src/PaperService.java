package sale.myteam.android;

import android.app.*;
import android.os.*;
import android.content.Intent;

/** Keep the existing paired relay and paper worker alive only during a user download. */
public final class PaperService extends Service {
    private static final String CHANNEL="paper-transfer";
    @Override public void onCreate() {
        super.onCreate();
        NotificationChannel channel=new NotificationChannel(CHANNEL,"论文下载",NotificationManager.IMPORTANCE_LOW);
        channel.setShowBadge(false);
        getSystemService(NotificationManager.class).createNotificationChannel(channel);
        PendingIntent open=PendingIntent.getActivity(this,0,new Intent(this,Main.class)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP|Intent.FLAG_ACTIVITY_CLEAR_TOP),PendingIntent.FLAG_IMMUTABLE);
        Notification note=new Notification.Builder(this,CHANNEL).setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("正在下载论文").setContentText("返回 Myteam 查看下载进度")
            .setContentIntent(open).setOnlyAlertOnce(true).setOngoing(true).build();
        try {startForeground(8,note);} catch(RuntimeException unavailable){stopSelf();}
    }
    @Override public int onStartCommand(Intent i,int flags,int id){return START_NOT_STICKY;}
    @Override public IBinder onBind(Intent intent){return null;}
    @Override public void onTimeout(int id,int type){stopSelf();}
}
