package sale.myteam.android;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Color;
import android.hardware.Camera;
import android.os.Bundle;
import android.view.*;
import android.widget.*;
import com.google.zxing.*;
import com.google.zxing.common.HybridBinarizer;
import com.google.zxing.qrcode.QRCodeReader;
import java.util.concurrent.*;

/** Back camera preview. Only the luminance plane is decoded, entirely on device. */
@SuppressWarnings("deprecation")
public final class Scanner extends Activity implements SurfaceHolder.Callback {
    private Camera camera;
    private SurfaceHolder surface;
    private final ExecutorService worker=Executors.newSingleThreadExecutor();
    private boolean active;
    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        FrameLayout frame=new FrameLayout(this);
        SurfaceView view=new SurfaceView(this);
        view.getHolder().addCallback(this);
        frame.addView(view);
        TextView label=new TextView(this);
        label.setGravity(Gravity.CENTER);
        label.setBackgroundColor(0xb8302921);
        label.setTextColor(Color.WHITE);
        label.setTextSize(17);
        label.setPadding(24,56,24,96);
        label.setText("对准 Mac 上的 Myteam 配对二维码\n点这里返回输入配对码");
        label.setOnClickListener(v->finish());
        frame.addView(label,new FrameLayout.LayoutParams(-1,-2,Gravity.BOTTOM));
        setContentView(frame);
    }
    public void surfaceCreated(SurfaceHolder h){ surface=h; open(); }
    public void surfaceChanged(SurfaceHolder h,int format,int w,int height){}
    public void surfaceDestroyed(SurfaceHolder h){ surface=null; release(); }
    @Override protected void onResume(){ super.onResume(); active=true; open(); }
    @Override protected void onPause(){ active=false; release(); super.onPause(); }
    @Override protected void onDestroy(){ worker.shutdownNow(); super.onDestroy(); }
    private void release(){
        Camera old=camera;
        camera=null;
        if(old!=null) old.release();
    }
    private void open() {
        if (!active || surface==null || camera!=null) return;
        try {
            camera=Camera.open();
            Camera.Parameters p=camera.getParameters();
            if (p.getSupportedFocusModes().contains(Camera.Parameters.FOCUS_MODE_CONTINUOUS_PICTURE))
                p.setFocusMode(Camera.Parameters.FOCUS_MODE_CONTINUOUS_PICTURE);
            camera.setParameters(p);
            camera.setDisplayOrientation(90);
            camera.setPreviewDisplay(surface);
            camera.startPreview();
            camera.setOneShotPreviewCallback(this::frame);
        } catch(Exception e) {
            release();
            Toast.makeText(this,"无法打开相机，请改用配对码。",Toast.LENGTH_LONG).show();
            finish();
        }
    }
    private void frame(byte[] image,Camera source) {
        if(source!=camera || !active) return;
        Camera.Size size=source.getParameters().getPreviewSize();
        worker.execute(()->{
            try {
                LuminanceSource y=new PlanarYUVLuminanceSource(image,size.width,size.height,0,0,size.width,size.height,false);
                String qr=new QRCodeReader().decode(new BinaryBitmap(new HybridBinarizer(y))).getText();
                if(qr.startsWith("myteam-pair-v1:") && qr.length()<=1024) {
                    runOnUiThread(()->{
                        if(camera==source) { setResult(RESULT_OK,new Intent().putExtra("invite",qr)); finish(); }
                    });
                    return;
                }
            } catch(Exception ignored) { /* Try the next frame. */ }
            runOnUiThread(()->{ if(camera==source) source.setOneShotPreviewCallback(this::frame); });
        });
    }
}
