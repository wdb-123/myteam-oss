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
    private WebView web;
    private boolean active,loaded,imeVisible;
    private String asset(String name) throws IOException {
        try (InputStream in=getAssets().open(name); ByteArrayOutputStream out=new ByteArrayOutputStream()) {
            byte[] buf=new byte[16384];
            for(int n;(n=in.read(buf))!=-1;) out.write(buf,0,n);
            return out.toString("UTF-8");
        }
    }

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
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
            for(String file:new String[]{"remote-math.js","remote-markdown.js","Transcript.js","client.js"})
                source.append(asset(file)).append("\n;\n");
            String icon;
            try(InputStream in=getAssets().open("icon.png")) {
                Bitmap bmp=BitmapFactory.decodeStream(in);
                ByteArrayOutputStream png=new ByteArrayOutputStream();
                Bitmap.createScaledBitmap(bmp,192,192,true).compress(Bitmap.CompressFormat.PNG,100,png);
                icon=Channel.encode(png.toByteArray());
            }
            String template=asset("Transcript.html");
            String nonce=UUID.randomUUID().toString();
            String html=template.substring(0,template.indexOf("<body>"))
                .replace("default-src 'none';","default-src 'none'; script-src 'nonce-"+nonce+"'; frame-src 'none';")
                + "<style>"+asset("client.css")+"</style><body>"
                + asset("shell.html").replace("@@ICON@@",icon).replace("@@TRANSCRIPT@@",
                    template.substring(template.indexOf("<body>")+6,template.indexOf("</body>")))
                + "<script nonce=\""+nonce+"\">"+source+"</script></body></html>";
            web.loadDataWithBaseURL("https://local.myteam.invalid/",html,"text/html","UTF-8",null);
        } catch(IOException fail) { throw new IllegalStateException(fail); }
    }

    private void event(JSONObject data) {
        if(isDestroyed()) return;
        web.evaluateJavascript("window.receive && receive(JSON.parse("+JSONObject.quote(data.toString())+"))",null);
    }
    @Override protected void onResume() {
        super.onResume();
        active=true;
        if(loaded) relay.start();
    }
    @Override protected void onPause() {
        active=false;
        if(loaded) relay.stop();
        super.onPause();
    }
    @Override protected void onDestroy(){ relay.close(); web.destroy(); super.onDestroy(); }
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
    @Override protected void onActivityResult(int id,int result,Intent data) {
        super.onActivityResult(id,result,data);
        if(id==11 && result==RESULT_OK && data!=null) relay.claim(data.getStringExtra("invite"));
    }

    final class Actions {
        @JavascriptInterface public void scanCode() { runOnUiThread(Main.this::scan); }
        @JavascriptInterface public void claim(String code) { runOnUiThread(()->relay.claim(code)); }
        @JavascriptInterface public void forget() {
            runOnUiThread(()->new AlertDialog.Builder(Main.this).setTitle("清除此手机上的配对？")
                .setMessage("下次需要重新扫码。要撤销设备授权，请在 Mac 的配对列表中移除本机。")
                .setNegativeButton("取消",null).setPositiveButton("清除",(d,i)->{relay.forget();recreate();}).show());
        }
        @JavascriptInterface public void send(String data) {
            try {
                JSONObject packet=new JSONObject(data);
                if(packet.getString("t").matches("hello|history|task|answer|dismissAsk|library|document|media|cancelDocument|devices|providers|switchTeam|tokenUsage|screen|closeScreen"))
                    runOnUiThread(()->{ if(active) relay.send(packet); else event(Relay.obj("t","sendFailed","id",packet.optString("id"))); });
            } catch(JSONException ignored) {}
        }
        @JavascriptInterface public String uuid() { return UUID.randomUUID().toString(); }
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
            if(text.length()>23000000) return;
            try {
                File file=File.createTempFile("paper-",".pdf",getCacheDir());
                try {
                    try(FileOutputStream stream=new FileOutputStream(file)) {stream.write(Channel.decode(text));}
                    PdfRenderer renderer=new PdfRenderer(ParcelFileDescriptor.open(file,ParcelFileDescriptor.MODE_READ_ONLY));
                    runOnUiThread(()->showPaper(renderer));
                } finally { file.delete(); }
            } catch(Exception e){ runOnUiThread(()->Toast.makeText(Main.this,"PDF 无法打开。",Toast.LENGTH_LONG).show()); }
        }
    }

    private void showPaper(PdfRenderer pdf) {
        if(!active || pdf.getPageCount()==0) {pdf.close();return;}
        Dialog dialog=new Dialog(this,android.R.style.Theme_Material_Light_NoActionBar);
        LinearLayout column=new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);
        column.setFitsSystemWindows(true);
        LinearLayout bar=new LinearLayout(this);
        Button done=new Button(this),prev=new Button(this),next=new Button(this);
        done.setText("关闭");prev.setText("上一页");next.setText("下一页");
        TextView page=new TextView(this);
        page.setGravity(Gravity.CENTER);
        bar.addView(done);bar.addView(prev);bar.addView(page,new LinearLayout.LayoutParams(0,-1,1));bar.addView(next);
        column.addView(bar);
        ScrollView scroll=new ScrollView(this);
        ImageView paper=new ImageView(this);
        paper.setAdjustViewBounds(true);
        scroll.addView(paper,new ScrollView.LayoutParams(-1,-2));
        column.addView(scroll,new LinearLayout.LayoutParams(-1,0,1));
        int[] at={0};
        Runnable paint=()->{
            try(PdfRenderer.Page p=pdf.openPage(at[0])) {
                double scale=2000.0/Math.max(p.getWidth(),p.getHeight());
                Bitmap bitmap=Bitmap.createBitmap(Math.max(1,(int)(scale*p.getWidth())),Math.max(1,(int)(scale*p.getHeight())),Bitmap.Config.ARGB_8888);
                bitmap.eraseColor(Color.WHITE);
                p.render(bitmap,null,null,PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY);
                paper.setImageBitmap(bitmap);
                scroll.scrollTo(0,0);
                page.setText((at[0]+1)+" / "+pdf.getPageCount());
                prev.setEnabled(at[0]>0);next.setEnabled(at[0]+1<pdf.getPageCount());
            } catch(RuntimeException error) { dialog.dismiss(); }
        };
        done.setOnClickListener(v->dialog.dismiss());
        prev.setOnClickListener(v->{at[0]--;paint.run();});
        next.setOnClickListener(v->{at[0]++;paint.run();});
        dialog.setOnDismissListener(d->pdf.close());
        dialog.setContentView(column);dialog.show();paint.run();
    }
}
