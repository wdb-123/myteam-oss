package sale.myteam.android;

import android.app.*;
import android.content.*;
import android.graphics.*;
import android.graphics.pdf.PdfRenderer;
import android.os.*;
import android.text.*;
import android.view.*;
import android.widget.*;
import android.webkit.*;
import java.io.*;

import java.util.*;
import java.util.concurrent.*;
import org.json.*;

/**
 * The original PDF is never modified. Pages scroll as one continuous column, cropped to the text
 * margins so body text is readable at the default width. Note coordinates refer to the unscaled page.
 */
final class PaperReader extends Dialog {
    interface Translate { void run(String mode,int index); }
    private TextView translate,localStatus,banner,zoomButton;
    private boolean cnMode;
    private OfflinePaper local;
    private boolean localVisible,localUsed;
    private ScrollView textView;
    private LinearLayout textBody;
    private LinearLayout[] sections;
    private final Set<Integer> filled=new HashSet<>();
    /** The page the text view should show until the reader scrolls it. */
    private int textTarget=-1;
    private final ExecutorService textWorker=Executors.newSingleThreadExecutor();
    /** One toggle names the other version, so the top bar keeps a single translation control. */
    private void updateToggle(){
        if(translate==null)return;
        boolean zh=cnMode||localVisible;
        translate.setText(zh?"看原文":"看中文");
        translate.setContentDescription(zh?"切换到原文":chineseReady?"切换到中文译本":"看中文，全文翻译或查询进度");
    }
    /** The phone translation reads as text, paragraph by paragraph, never pasted over the page image. */
    private void localVisible(boolean show){
        if(localVisible==show)return;
        localVisible=show;updateToggle();closeCard();
        if(show){
            textView.setVisibility(View.VISIBLE);
            fillText();
        }else{
            int at=textPage();
            textView.setVisibility(View.GONE);textTarget=-1;
            if(at>=0&&at!=index)page.go(at);
            count.setText((index+1)+" / "+pdf.getPageCount());
        }
        zoomButton.setVisibility(show?View.GONE:View.VISIBLE);mark.setVisibility(show?View.GONE:View.VISIBLE);
        if(show&&page.marking)setMarking(false);
    }
    private boolean anyCached(){
        if(local==null)return false;
        for(int n=0;n<pdf.getPageCount();n++)if(local.cached(n))return true;
        return false;
    }
    private TextView paragraph(String text,int size,int color,float spacing){
        TextView t=new TextView(getContext());t.setText(text);t.setTextSize(size);t.setTextColor(color);
        t.setLineSpacing(0,spacing);t.setTextIsSelectable(true);return t;
    }
    private void sectionHeader(LinearLayout s,int n,String note){
        s.removeAllViews();
        TextView h=label("第 "+(n+1)+" 页"+(note==null?"":" · "+note),13,HINT);
        h.setGravity(Gravity.START);h.setPadding(0,dp(22),0,dp(6));
        s.addView(h);
    }
    private void fillText(){
        if(disposed)return;
        int count=pdf.getPageCount();
        if(sections==null){
            sections=new LinearLayout[count];
            TextView intro=label("手机离线译文 · 每段下面是原文。链接、公式和扫描页保留原文，精读请核对原文。",12,HINT);
            intro.setGravity(Gravity.START);intro.setPadding(0,dp(8),0,0);
            textBody.addView(intro);
            for(int n=0;n<count;n++){
                LinearLayout s=new LinearLayout(getContext());s.setOrientation(LinearLayout.VERTICAL);
                sectionHeader(s,n,"尚未翻译");
                sections[n]=s;textBody.addView(s);
            }
        }
        final int first=index;
        textTarget=first;
        textView.post(this::keepTarget);
        textWorker.execute(()->{
            List<Integer> order=new ArrayList<>();
            for(int n=first;n<count;n++)order.add(n);
            for(int n=0;n<first;n++)order.add(n);
            for(int n:order){
                if(disposed||!localVisible)return;
                if(filled.contains(n)||local==null||!local.cached(n))continue;
                PocketPage text=local.load(n);
                if(text!=null)ui.post(()->fillSection(n,text));
            }
        });
    }
    private void fillSection(int n,PocketPage text){
        if(disposed||sections==null||n<0||n>=sections.length)return;
        int before=textView.getScrollY(),anchor=textPage();
        int oldTop=anchor>=0?sections[anchor].getTop():0;
        LinearLayout s=sections[n];
        List<String[]> rows=text.pairs();
        sectionHeader(s,n,rows.isEmpty()?"没有可提取的文字，保留原页":null);
        for(String[] row:rows){
            boolean kept=row[1].isEmpty();
            TextView zh=paragraph(kept?row[0]:row[1],kept?15:17,INK,1.45f);
            zh.setPadding(0,dp(10),0,dp(2));
            s.addView(zh);
            if(!kept){
                TextView en=paragraph(row[0],13,HINT,1.3f);
                s.addView(en);
            }else{
                TextView tag=label("保留原文",11,HINT);tag.setGravity(Gravity.START);tag.setPadding(0,0,0,0);
                s.addView(tag);
            }
        }
        filled.add(n);
        // Keep the paragraph being read in place while earlier pages fill in.
        if(textTarget>=0)textView.post(this::keepTarget);
        else if(anchor>=0&&n<anchor)textView.post(()->textView.scrollTo(0,before+sections[anchor].getTop()-oldTop));
    }
    private void keepTarget(){
        if(sections!=null&&textTarget>=0&&textTarget<sections.length)textView.scrollTo(0,sections[textTarget].getTop());
    }
    private int textPage(){
        if(sections==null)return -1;
        int y=textView.getScrollY()+dp(40);
        for(int n=sections.length-1;n>=0;n--)if(sections[n].getTop()<=y)return n;
        return 0;
    }
    private void showLocal(boolean all,boolean download){
        localUsed=true;localVisible(true);
        if(local.running)return;
        localStatus.setVisibility(View.VISIBLE);
        localStatus.setText("准备本机翻译…");
        local.start(index,pdf.getPageCount(),all,download);
    }
    private void options(){
        if(local.running){
            new AlertDialog.Builder(getContext()).setTitle("本机翻译中")
                .setMessage("已译段落会自动缓存。")
                .setPositiveButton("暂停", (d,i)->local.cancel()).setNegativeButton("继续",null).show();
            return;
        }
        boolean installed=local.ready();
        AlertDialog.Builder dlg=new AlertDialog.Builder(getContext()).setTitle("手机离线翻译")
            .setMessage((HyEngine.supported()?"Hy-MT3 · 并行翻译，另需约 1 GB 加速缓存。\n":"")+(installed?"混元翻译 1.8B · 440 MB":"从 ModelScope 下载混元翻译 1.8B（约 440 MB），建议使用 Wi-Fi。")+
                "\n论文只在手机上翻译，不消耗 AI 账号额度。译文按段落显示在原文下方，先翻当前页，全文翻译可在后台继续，重开可续译。")
            .setPositiveButton(installed?"翻译全文":"下载并翻全文",(d,i)->showLocal(true,!installed))
            .setNegativeButton(installed?"只翻本页":"下载并翻本页",(d,i)->showLocal(false,!installed));
        if(installed)dlg.setNeutralButton("移除模型",(d,i)->new AlertDialog.Builder(getContext())
            .setMessage("移除本机模型和加速缓存？论文和已缓存译文会保留。")
            .setNegativeButton("取消",null).setPositiveButton("移除",(a,b)->local.removeModel()).show());
        else dlg.setNeutralButton("取消",null);
        dlg.show();
    }
    private void onLocal(int n,PocketPage overlay,String status){
        if(disposed)return;
        if(overlay!=null&&sections!=null)fillSection(n,overlay);
        if(overlay!=null)tapFromPage(n,overlay);
        if(status!=null){
            localStatus.setText(status+(local.running?"   ·   暂停":""));
            if(!local.running){
                localStatus.setVisibility(View.GONE);
                if(!anyCached())localVisible(false);
                hint(status);
            }
        }
    }
    private boolean chineseReady;
    private String translationStatus="";
    private void toggleButton(Runnable tap) {
        translate=action(top,"",CLAY,tap);
        android.graphics.drawable.GradientDrawable bg=new android.graphics.drawable.GradientDrawable();
        bg.setColor(0xfff3ebda);bg.setCornerRadius(dp(9));translate.setBackground(bg);
        LinearLayout.LayoutParams lp=new LinearLayout.LayoutParams(-2,dp(34));
        lp.gravity=Gravity.CENTER_VERTICAL;translate.setLayoutParams(lp);
        updateToggle();
    }
    void progress(String text,boolean ready) {
        if(translate==null||disposed||cnMode||localVisible)return;
        translationStatus=text;
        chineseReady=ready;updateToggle();
        if(ready)hint("译本已下载，点「看中文」切换");
    }
    private void chooseTranslation(Translate action) {
        if(local==null&&chineseReady){action.run("open",index);return;}
        // At most four choices; the AI tool is asked only after picking a Mac translation.
        List<String> choices=new ArrayList<>();
        List<Runnable> steps=new ArrayList<>();
        if(local!=null){choices.add("手机离线翻译 · 免费"+(local.ready()?"":" · 需下载 440 MB"));steps.add(this::options);}
        choices.add(chineseReady?"查看 Mac 中文译本":translationStatus.isEmpty()?"获取 Mac 已有译本或进度":translationStatus+" · 刷新");
        steps.add(()->action.run(chineseReady?"open":"status",index));
        choices.add("Mac 轻量翻译 · 省额度");steps.add(()->chooseTool(action,true));
        choices.add("Mac 标准翻译");steps.add(()->chooseTool(action,false));
        new AlertDialog.Builder(getContext()).setTitle("翻译成中文").setItems(choices.toArray(new String[0]),(d,i)->steps.get(i).run())
            .setNegativeButton("关闭",null).show();
        if(!translationStatus.isEmpty())hint(translationStatus);
    }
    private void chooseTool(Translate action,boolean light) {
        String[] tools={"Codex","Claude Code","Cursor"};
        String[] labels=light?new String[]{"Codex · Mini / Nano","Claude · Haiku","Cursor · Flash / Haiku / Mini"}
            :new String[]{"Codex","Claude","Cursor"};
        new AlertDialog.Builder(getContext()).setTitle(light?"轻量翻译用哪个工具":"标准翻译用哪个工具").setItems(labels,(d,i)->
            new AlertDialog.Builder(getContext()).setTitle(labels[i])
                .setMessage((light?"需 Mac 0.27.46。找不到轻量模型时会停止，不自动使用默认模型。":"使用该工具的默认模型。")+"Mac 逐页向所选 AI 发送论文文字，使用该账号额度。已译页面会复用，不影响带读模型。")
                .setNegativeButton("取消",null).setPositiveButton("开始翻译",(dialog,which)->action.run((light?"light/":"")+tools[i],index)).show())
            .setNegativeButton("返回",(d,i)->chooseTranslation(action)).show();
    }
    /** Rare reader actions live here so the top bar stays short. */
    private void moreMenu(Translate translator) {
        List<String> labels=new ArrayList<>(Arrays.asList("我的批注（"+notes.length()+"）","我的提问（"+asks.length()+"）","跳转到页"));
        if(paper.optBoolean("reading")&&paper.optJSONObject("job")==null)labels.add("重新解读");
        if(translator!=null&&!cnMode)labels.add("翻译方式");
        new AlertDialog.Builder(getContext()).setItems(labels.toArray(new String[0]),(d,i)->{
            String picked=labels.get(i);
            if(i==0)listNotes();
            else if(i==1)listAsks();
            else if(i==2)jump();
            else if(picked.equals("重新解读"))redoReading();
            else chooseTranslation(translator);
        }).show();
    }
    interface Guide { void ask(String id,int page,String study,String question,String excerpt,String picture); }
    private final PdfRenderer pdf;
    private final SharedPreferences store;
    private final String key;
    private final Guide guide;
    private final ExecutorService worker=Executors.newSingleThreadExecutor();
    private final Handler ui=new Handler(Looper.getMainLooper());
    private final Surface page;
    private final LinearLayout top,bottom;
    private final TextView count,read,ask;
    private TextView mark;
    private final JSONArray notes;
    private int index=-1;
    private boolean disposed;
    private String excerpt="";
    private static final int PAPER=0xfffffaf0, INK=0xff352f28, CLAY=0xffa3492e, HINT=0xff716456, DESK=0xffefe9dd;
    private int dp(int n){return Math.round(n*getContext().getResources().getDisplayMetrics().density);}
    private TextView label(String s,int size,int color) {
        TextView t=new TextView(getContext());t.setText(s);t.setTextSize(size);t.setTextColor(color);
        t.setGravity(Gravity.CENTER);t.setPadding(dp(6),0,dp(6),0);return t;
    }
    private TextView action(LinearLayout bar,String title,int color,Runnable onTap) {
        TextView v=label(title,14,color);v.setMinWidth(dp(44));v.setOnClickListener(x->onTap.run());
        android.util.TypedValue val=new android.util.TypedValue();
        if(getContext().getTheme().resolveAttribute(android.R.attr.selectableItemBackground,val,true))v.setBackgroundResource(val.resourceId);
        bar.addView(v,new LinearLayout.LayoutParams(-2,-1,bar==bottom?1:0));return v;
    }
    PaperReader(Activity a,PdfRenderer renderer,String title,String hash,int initialPage,String mode,byte[] source,Translate translator,Guide guide){
        super(a,android.R.style.Theme_Material_Light_NoActionBar);
        this.pdf=renderer;this.guide=guide;key=hash;pdfBytes=source;
        store=a.getSharedPreferences("paper-notes",Context.MODE_PRIVATE);
        JSONArray entries;
        try{entries=new JSONArray(store.getString(key,"[]"));}catch(JSONException invalid){entries=new JSONArray();}
        notes=entries;
        JSONArray asked;
        try{asked=new JSONArray(store.getString(key+".asks","[]"));}catch(JSONException invalid){asked=new JSONArray();}
        asks=asked;
        LinearLayout root=new LinearLayout(getContext());root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(PAPER);root.setFitsSystemWindows(true);
        top=new LinearLayout(getContext());bottom=new LinearLayout(getContext());
        page=new Surface(getContext());
        action(top,"关闭",HINT,this::dismiss);
        TextView caption=label(title,15,INK);caption.setSingleLine();caption.setEllipsize(TextUtils.TruncateAt.END);
        top.addView(caption,new LinearLayout.LayoutParams(0,-1,1));
        textView=new ScrollView(getContext());textBody=new LinearLayout(getContext());
        textBody.setOrientation(LinearLayout.VERTICAL);textBody.setPadding(dp(20),0,dp(20),dp(40));
        textView.addView(textBody);textView.setBackgroundColor(PAPER);textView.setVisibility(View.GONE);
        textView.setOnTouchListener((v,e)->{if(e.getActionMasked()==MotionEvent.ACTION_DOWN)textTarget=-1;return false;});
        textView.setOnScrollChangeListener((v,x,y,ox,oy)->{int p=textPage();if(p>=0&&localVisible)PaperReader.this.count.setText((p+1)+" / "+pdf.getPageCount());});
        if(translator!=null){
            boolean cn=cnMode=mode.equals("看原文");chineseReady=mode.equals("看中文");
            if(!cn&&source!=null&&OfflinePaper.available())local=OfflinePaper.attach(a,hash,source,this::onLocal);
            toggleButton(()->{
                if(cn)translator.run("original",index);
                else if(localVisible)localVisible(false);
                else if(local!=null&&(local.running||anyCached())){
                    localUsed=true;localVisible(true);
                }else chooseTranslation(translator);
            });
            if(!cn)translate.setOnLongClickListener(v->{chooseTranslation(translator);return true;});
        }
        TextView more=action(top,"⋯",INK,()->moreMenu(translator));more.setTextSize(22);more.setContentDescription("更多：我的批注、我的提问、跳页、翻译方式");
        count=action(bottom,"",HINT,this::jump);count.setContentDescription("跳转到页");
        zoomButton=action(bottom,"栏宽",INK,()->page.toggleZoom());
        mark=action(bottom,"批注",CLAY,()->setMarking(!page.marking));
        ask=action(bottom,"问 AI",CLAY,()->{
            JSONObject open=latestWaiting();
            if(open==null)open=latestAsk(index,null);
            if(open!=null)showAnswer(open);else askSheet(index,null,"");
        });
        read=action(bottom,"AI 解读",CLAY,this::readingAction);
        read.setOnLongClickListener(v->{redoReading();return true;});
        root.addView(top,-1,dp(46));
        localStatus=label("",12,CLAY);localStatus.setVisibility(View.GONE);
        localStatus.setOnClickListener(v->{if(local!=null&&local.running)local.cancel();});
        root.addView(localStatus,-1,dp(30));
        aiStatus=label("",13,CLAY);aiStatus.setBackgroundColor(0xfff6ece2);aiStatus.setSingleLine();aiStatus.setEllipsize(TextUtils.TruncateAt.END);
        aiStatus.setVisibility(View.GONE);aiStatus.setOnClickListener(v->statusTapped());
        root.addView(aiStatus,-1,dp(32));
        migrateAnswers();updateAi();
        banner=label("批注：在页面上拖出一个框，或轻点一处写笔记　·　点这里退出",13,0xfffffaf0);
        banner.setBackgroundColor(CLAY);banner.setVisibility(View.GONE);banner.setOnClickListener(v->setMarking(false));
        root.addView(banner,-1,dp(36));
        body=new FrameLayout(getContext());
        body.addView(page,-1,-1);body.addView(textView,-1,-1);
        root.addView(body,new LinearLayout.LayoutParams(-1,0,1));
        root.addView(bottom,-1,dp(50));setContentView(root);
        getWindow().setLayout(-1,-1);
        setOnDismissListener(d->{
            disposed=true;if(local!=null)local.dispose();ui.removeCallbacksAndMessages(null);
            tapWorker.shutdownNow();
            textWorker.shutdownNow();
            worker.execute(pdf::close);worker.shutdown();
        });
        int start=Math.min(pdf.getPageCount()-1,Math.max(0,initialPage>=0?initialPage:store.getInt(key+".page",0)));
        pageChanged(start);
        page.open(start);
        if(local!=null&&local.running){
            localUsed=true;localVisible(true);localStatus.setVisibility(View.VISIBLE);
            localStatus.setText("正在后台翻译 · 暂停");
        }
        if(!store.getBoolean("zoom-hint",false)){
            store.edit().putBoolean("zoom-hint",true).apply();
            hint("上下滑动连续翻页。双击一栏放大到栏宽，双指自由缩放");
        }
    }
    private void setMarking(boolean on){
        if(on)closeCard();
        page.marking=on;page.area=null;page.invalidate();
        mark.setText(on?"完成":"批注");
        mark.setBackgroundColor(on?0xfff5e1d5:Color.TRANSPARENT);
        banner.setVisibility(on?View.VISIBLE:View.GONE);
    }
    private void hint(String text){Toast.makeText(getContext(),text,Toast.LENGTH_SHORT).show();}
    private void go(int n){page.go(n);}
    /** The page in the upper part of the screen is the current one: AI 带读, notes and the saved position follow it. */
    private void pageChanged(int n){
        if(n<0||n>=pdf.getPageCount()||disposed||n==index)return;
        index=n;store.edit().putInt(key+".page",n).apply();
        count.setText((n+1)+" / "+pdf.getPageCount());
        excerpt="";
        if(local!=null)local.prioritize(n);
        if(tapsOn())loadBlocks(n,null);
        if(Build.VERSION.SDK_INT>=35){
            worker.execute(()->{
                if(disposed||index!=n)return;
                try(PdfRenderer.Page src=pdf.openPage(n)){
                    StringBuilder text=new StringBuilder();
                    for(android.graphics.pdf.content.PdfPageTextContent item:src.getTextContents()){
                        text.append(item.getText()).append(' ');if(text.length()>=2200)break;
                    }
                    String extract=text.substring(0,Math.min(2200,text.length()));
                    ui.post(()->{if(!disposed&&index==n)excerpt=extract;});
                }catch(RuntimeException ignored){}
            });
        }
    }
    private void jump(){
        EditText input=new EditText(getContext());input.setInputType(InputType.TYPE_CLASS_NUMBER);
        input.setHint("1 – "+pdf.getPageCount());
        new AlertDialog.Builder(getContext()).setTitle("跳转到页").setView(input).setNegativeButton("取消",null)
            .setPositiveButton("前往",(d,i)->{try{int n=Integer.parseInt(input.getText().toString());
                if(n<1||n>pdf.getPageCount())throw new NumberFormatException();
                if(localVisible&&sections!=null){textTarget=n-1;keepTarget();}
                else go(n-1);
            }catch(NumberFormatException e){hint("页码超出范围");}}).show();
    }
    // ---- 点一段看译文 ----
    // One tap on a paragraph highlights it and shows its Chinese next to it. Blocks come from the
    // offline engine's Pdfium (TextBlocks, grouped strictly); the translation from this phone's
    // offline model, else the Mac's built-in system translation. Neither uses AI quota.
    private final byte[] pdfBytes;
    private FrameLayout body;
    private final ExecutorService tapWorker=Executors.newSingleThreadExecutor();
    private final Map<Integer,List<TextBlocks.Box>> tapBlocks=new HashMap<>();
    private final Set<Integer> tapLoading=new HashSet<>();
    private final Map<String,String> tapCache=new HashMap<>();
    private final Map<String,String[]> macTaps=new HashMap<>();
    private LinearLayout card;
    private ScrollView cardScroll;
    private TextView cardText,cardNote;
    private ProgressBar cardSpin;
    int tapPage=-1;
    TextBlocks.Box tapBox;
    private String tapId,tapText,tapWaitPage;
    private boolean tapFigure;
    private TextView zoomAction,answerAction;
    private boolean tapsOn(){return local!=null&&!cnMode&&!localVisible;}
    private void loadBlocks(int n,Runnable then){
        if(tapBlocks.containsKey(n)){if(then!=null)then.run();return;}
        if(!tapLoading.add(n)&&then==null)return;
        tapWorker.execute(()->{
            List<TextBlocks.Box> found;
            try{found=TextBlocks.tappable(PocketPage.glyphs(pdfBytes,n));}
            catch(Throwable unavailable){android.util.Log.w("MyteamTap","no text layer on page "+(n+1),unavailable);found=new ArrayList<>();}
            final List<TextBlocks.Box> blocks=found;
            ui.post(()->{
                tapLoading.remove(n);
                if(disposed)return;
                tapBlocks.put(n,blocks);
                if(then!=null)then.run();
            });
        });
    }
    /** True when the tap is handled here; false lets it toggle the toolbars. */
    boolean tapAt(int p,float x,float y,float k){
        if(!tapsOn())return false;
        if(tapBlocks.containsKey(p))return pickAt(p,x,y,k);
        loadBlocks(p,()->{if(!pickAt(p,x,y,k))toggleBars();});return true;
    }
    /** A figure or table by its caption first, then the paragraph under the finger. */
    private boolean pickAt(int p,float x,float y,float k){
        List<TextBlocks.Box> blocks=tapBlocks.get(p);
        if(blocks==null)return false;
        TextBlocks.Figure f=TextBlocks.figure(blocks,x,y);
        if(f!=null){
            TextBlocks.Box area=page.ink(p,f.area);
            float slop=dp(12)/k;
            if(area!=null&&x>=area.l-slop&&x<=area.r+slop&&y>=area.t-slop&&y<=area.b+slop){
                openCard(p,area,blocks.get(f.caption).text,true);return true;
            }
        }
        int i=TextBlocks.hit(blocks,x,y,dp(6)/k);
        if(i<0)return false;
        openCard(p,blocks.get(i),blocks.get(i).text,false);return true;
    }
    private void toggleBars(){
        int mode=top.getVisibility()==View.VISIBLE?View.GONE:View.VISIBLE;
        top.setVisibility(mode);bottom.setVisibility(mode);
    }
    private TextView cardAction(LinearLayout row,String title,Runnable tap){
        TextView v=label(title,14,CLAY);v.setPadding(dp(10),dp(6),dp(10),dp(6));v.setOnClickListener(x->tap.run());
        row.addView(v,new LinearLayout.LayoutParams(-2,-2));return v;
    }
    private void buildCard(){
        card=new LinearLayout(getContext());card.setOrientation(LinearLayout.VERTICAL);
        android.graphics.drawable.GradientDrawable bg=new android.graphics.drawable.GradientDrawable();
        bg.setColor(0xfffffdf8);bg.setCornerRadius(dp(12));bg.setStroke(dp(1),0xffe2cfc2);
        card.setBackground(bg);card.setElevation(dp(8));card.setPadding(dp(14),dp(10),dp(6),dp(4));
        card.setClickable(true);
        cardText=new TextView(getContext());cardText.setTextSize(16);cardText.setTextColor(INK);cardText.setLineSpacing(0,1.25f);
        cardText.setTextIsSelectable(true);cardText.setPadding(0,0,dp(8),0);
        cardScroll=new ScrollView(getContext());cardScroll.addView(cardText);
        card.addView(cardScroll,new LinearLayout.LayoutParams(-1,-2));
        LinearLayout row=new LinearLayout(getContext());row.setGravity(Gravity.CENTER_VERTICAL);
        cardSpin=new ProgressBar(getContext(),null,android.R.attr.progressBarStyleSmall);
        row.addView(cardSpin,new LinearLayout.LayoutParams(dp(16),dp(16)));
        cardNote=label("",12,HINT);cardNote.setGravity(Gravity.START|Gravity.CENTER_VERTICAL);cardNote.setSingleLine();cardNote.setEllipsize(TextUtils.TruncateAt.END);
        row.addView(cardNote,new LinearLayout.LayoutParams(0,-2,1));
        answerAction=cardAction(row,"看回答",()->{
            JSONObject a=latestAsk(tapPage,tapText,tapFigure);TextBlocks.Box area=tapBox;boolean figure=tapFigure;closeCard();
            if(a==null)return;
            // Answers asked before they kept their area get this figure's picture.
            if(figure&&area!=null&&!a.has("box")){
                try{a.put("box",new JSONArray().put(area.l).put(area.t).put(area.r).put(area.b));persistAsks();}catch(JSONException ignored){}
            }
            showAnswer(a);
        });
        answerAction.setTypeface(Typeface.DEFAULT_BOLD);
        zoomAction=cardAction(row,"放大",()->{int n=tapPage;TextBlocks.Box area=tapBox;closeCard();if(area!=null)page.showArea(n,area);});
        cardAction(row,"复制",()->{
            String text=tapCache.get(tapText);
            android.content.ClipboardManager clip=(android.content.ClipboardManager)getContext().getSystemService(Context.CLIPBOARD_SERVICE);
            clip.setPrimaryClip(ClipData.newPlainText("译文",text!=null?text:tapText));
            hint(text!=null?"已复制译文":"已复制原文");
        });
        cardAction(row,"问 AI",()->{
            int n=tapPage;String quote=tapText;TextBlocks.Box area=tapBox;boolean figure=tapFigure;closeCard();
            // A figure goes as a picture of its area, with the caption as the quote.
            askSheet(n,figure&&area!=null?new RectF(area.l,area.t,area.r,area.b):null,"",quote);
        });
        TextView close=cardAction(row,"✕",this::closeCard);close.setTextColor(HINT);close.setContentDescription("关闭译文");
        card.addView(row,new LinearLayout.LayoutParams(-1,-2));
        card.setVisibility(View.GONE);
        body.addView(card,new FrameLayout.LayoutParams(-1,-2));
    }
    boolean cardOpen(){return card!=null&&card.getVisibility()==View.VISIBLE;}
    void closeCard(){
        if(card!=null)card.setVisibility(View.GONE);
        tapId=null;tapBox=null;tapPage=-1;tapWaitPage=null;page.invalidate();
    }
    private void showCard(String text,String note,boolean busy){
        cardText.setText(text);cardNote.setText((tapFigure?"图注 · ":"")+note);cardSpin.setVisibility(busy?View.VISIBLE:View.GONE);
        card.setVisibility(View.VISIBLE);cardScroll.scrollTo(0,0);placeCard();
    }
    /** Under the paragraph when it fits, else above it, kept on screen; follows the page as it scrolls. */
    void placeCard(){
        if(!cardOpen()||tapBox==null||tapPage<0)return;
        float[] r=page.onScreen(tapPage,tapBox);
        int W=body.getWidth(),H=body.getHeight();
        if(W==0||r[3]<0||r[1]>H){closeCard();return;}
        int width=W-dp(24);
        cardScroll.getLayoutParams().height=-2;
        card.measure(View.MeasureSpec.makeMeasureSpec(width,View.MeasureSpec.EXACTLY),View.MeasureSpec.makeMeasureSpec(H,View.MeasureSpec.AT_MOST));
        int h=card.getMeasuredHeight(),max=Math.round(H*.42f);
        if(h>max){cardScroll.getLayoutParams().height=max-(h-cardScroll.getMeasuredHeight());h=max;}
        float below=r[3]+dp(8),above=r[1]-dp(8)-h;
        float y=below+h<=H?below:above>=0?above:Math.max(0,H-h-dp(8));
        FrameLayout.LayoutParams lp=(FrameLayout.LayoutParams)card.getLayoutParams();
        lp.width=width;lp.leftMargin=dp(12);lp.topMargin=Math.round(y);
        card.setLayoutParams(lp);
    }
    /** box: what is highlighted; text: what is translated (a figure's caption). */
    private void openCard(int p,TextBlocks.Box box,String text,boolean figure){
        if(card==null)buildCard();
        tapPage=p;tapBox=box;tapText=text;tapFigure=figure;page.invalidate();
        boolean asked=latestAsk(p,text,figure)!=null;
        answerAction.setVisibility(asked?View.VISIBLE:View.GONE);
        // Four actions do not fit a line: once there is an answer, 放大 gives way to it.
        zoomAction.setVisibility(figure&&!asked?View.VISIBLE:View.GONE);
        String id=UUID.randomUUID().toString();tapId=id;
        if(PaperTerms.literal(text)){showCard(text,"链接或符号，保留原文",false);return;}
        String known=tapCache.get(text);
        if(known!=null){showCard(known,"已翻译 · 本机缓存",false);return;}
        if(local.running){
            // The page job holds the model. Move it to this page and take the paragraph from its result.
            tapWaitPage=p+":"+id;local.prioritize(p);
            showCard("正在翻译…","全文翻译进行中，先译这一页",true);return;
        }
        showCard("正在翻译…",local.ready()?"手机离线翻译 · 免费":"手机离线模型未下载，改用 Mac 系统翻译",true);
        if(!local.ready()){macTranslate(id,p,text,"model");return;}
        local.translateOne(p,text,(zh,error)->{
            if(disposed)return;
            if(error==null){tapCache.put(text,zh);if(id.equals(tapId))showCard(zh,"手机离线翻译 · 免费",false);}
            else if(id.equals(tapId)){cardNote.setText("手机翻译失败，改用 Mac 系统翻译");macTranslate(id,p,text,error);}
        });
    }
    /** From onLocal: the page job reached the page a tap waits for. */
    private void tapFromPage(int n,PocketPage overlay){
        if(tapWaitPage==null||!tapWaitPage.startsWith(n+":")||tapText==null)return;
        boolean done=true;
        for(String[] pair:overlay.pairs()){
            if(pair[1].isEmpty()){done=false;continue;}
            if(pair[0].equals(tapText)||pair[0].contains(tapText)){
                tapCache.put(tapText,pair[1]);tapWaitPage=null;
                showCard(pair[1],"手机离线翻译 · 免费",false);return;
            }
        }
        if(done){tapWaitPage=null;macTranslate(tapId,n,tapText,"split");}
    }
    private void macTranslate(String id,int p,String text,String why){
        if(id==null)return;
        cardSpin.setVisibility(View.VISIBLE);
        macTaps.put(id,new String[]{why,text});
        guide.ask(id,p+1,"translate-text",text.length()>4000?text.substring(0,4000):text,"",null);
    }
    /** Mac answers arrive through reply/failStudy; true when the id was a tap. */
    private boolean macTapAnswer(String id,String text,boolean ok){
        String[] asked=macTaps.remove(id);
        if(asked==null)return false;
        String why=asked[0];
        if(ok&&!text.isEmpty())tapCache.put(asked[1],text);
        if(!id.equals(tapId))return true;
        if(ok&&!text.isEmpty())showCard(text,"Mac 系统翻译 · 免费",false);
        else showCard(text+(why.equals("model")?"\n\n可在「看中文」→「手机离线翻译」下载模型（约 440 MB，免费），之后不连 Mac 也能点段翻译。":""),
            "没有译出",false);
        return true;
    }
    // ---- AI ----
    // 解读: the whole paper, written by the researcher into the Mac library. The page owns it (it outlives
    // this reader) and reports its state through paperState. 问 AI: questions about this page or a box,
    // answered with a live draft and kept on the phone under 我的提问.
    private JSONObject paper=new JSONObject();
    private final JSONArray asks;
    private final Map<String,JSONObject> waiting=new LinkedHashMap<>();
    private String shownAsk;
    private TextView shownText;
    /** The answer being written, rendered like a finished one; redrawn at most every 300 ms. */
    private WebView shownWeb;
    private String liveText;
    private boolean livePending;
    private final Runnable liveRender=()->{livePending=false;if(shownWeb!=null&&liveText!=null)render(shownWeb,liveText);};
    private Dialog shownDialog;
    private JSONObject unseen;
    private boolean readingDone;
    private TextView aiStatus;
    private static final String DRAW="讲架构、流程或数据流时，必须画出来：用 ```text 代码块，每行一个模块，写成「名称：作用」，相邻模块之间单独一行「↓ 传递的内容」，一条链不超过 8 个模块、不分叉；有分支或反馈就另画一条链。";
    /** Pictures read better than prose: split the figure, draw its architecture as a chain both apps render as boxes. */
    private static final String FIGURE_PROMPT="讲清这张图或表。先用一两句给结论，再把图拆成几个部分（按子图 (a)(b)… 或区域），每部分一个小标题，讲它画的是什么、怎么读、说明什么。"
        +DRAW+"数值对比用 Markdown 表格。少用大段文字。";
    private static final String[] TOPICS={"讲讲这页","推导公式","看懂架构","怎么复现"};
    private static final String[] PROMPTS={
        "从基础讲清本页的关键思路：要解决的问题、做法和为什么有效，用一个具体的小例子说明，最后给一个自测问题。",
        "对照本页公式，逐一说明符号、维度和已知条件，不跳步地推导，并代入一个小数值验算。看不清的符号请指出，不能猜。",
        "沿一条样本从输入到输出讲清模块和张量流向，再解释训练与推理的差别、损失函数和各模块的作用。区分论文事实与推测。"+DRAW,
        "从关键实验反推数据、模型和评测，给出从最小可运行版本到完整复现的步骤、每步验收指标和常见错误。只写方案，不执行训练。"};
    private String person(){String p=paper.optString("person");return p.isEmpty()?"研究员":p;}
    private static String brief(String s){return s.length()>14?s.substring(0,13)+"…":s;}
    private void persistAsks(){store.edit().putString(key+".asks",asks.toString()).apply();}
    /** Answers from readers before 0.1.21 were kept per page. Fold them into 我的提问 once. */
    private void migrateAnswers(){
        boolean changed=false;
        SharedPreferences.Editor edit=store.edit();
        for(Map.Entry<String,?> e:new TreeMap<>(store.getAll()).entrySet()){
            if(!e.getKey().startsWith(key+".guide.")||!(e.getValue() instanceof String))continue;
            edit.remove(e.getKey());changed=true;
            String text=(String)e.getValue();
            if(text.length()<80)continue; // stored connection errors, not answers
            try{
                int n=Integer.parseInt(e.getKey().substring(key.length()+7));
                asks.put(new JSONObject().put("id",UUID.randomUUID().toString()).put("page",Math.max(0,n))
                    .put("q",n==-1?"速读":n==-2?"逆向复现":"AI 带读").put("answer",text).put("at",0));
            }catch(NumberFormatException|JSONException ignored){}
        }
        if(changed){edit.apply();persistAsks();}
    }
    void paperState(String json){
        JSONObject next;
        try{next=new JSONObject(json);}catch(JSONException e){return;}
        if(disposed)return;
        boolean running=paper.optJSONObject("job")!=null;
        String error=next.optString("error");
        if(running&&next.optJSONObject("job")==null&&next.optBoolean("reading"))readingDone=true;
        if(!error.isEmpty()&&!error.equals(paper.optString("error")))hint(error);
        paper=next;updateAi();
    }
    private JSONObject latestWaiting(){JSONObject last=null;for(JSONObject a:waiting.values())last=a;return last;}
    /** The newest ask, answered or still being written, on page n; about this quote when one is given. */
    private JSONObject latestAsk(int n,String quote){return latestAsk(n,quote,false);}
    /** figure: an older figure ask, saved before asks kept their quote, matches by its topic. */
    private JSONObject latestAsk(int n,String quote,boolean figure){
        JSONObject last=null;
        java.util.List<JSONObject> all=new ArrayList<>();
        for(int i=0;i<asks.length();i++)if(asks.optJSONObject(i)!=null)all.add(asks.optJSONObject(i));
        all.addAll(waiting.values());
        for(JSONObject a:all){
            if(a.optInt("page")!=n)continue;
            boolean same=quote==null||quote.equals(a.optString("quote",null))
                ||figure&&!a.has("quote")&&"讲讲这张图".equals(a.optString("q"));
            if(same)last=a;
        }
        return last;
    }
    private void updateAi(){
        if(disposed)return;
        JSONObject job=paper.optJSONObject("job");
        boolean has=paper.optBoolean("reading");
        read.setText(job!=null?"解读中":has?"解读":"AI 解读");
        read.setContentDescription(job!=null?person()+"正在解读全文，点按查看实时稿":has?"打开中文解读，长按重新解读"
            :"请"+person()+"通读全文写成中文解读，使用其 AI 额度");
        ask.setText(waiting.isEmpty()?"问 AI":"回答中");
        String line=null;
        JSONObject open=latestWaiting();
        if(open!=null){
            int c=open.optString("draft").length();
            line=person()+" 正在回答「"+brief(open.optString("q"))+"」"+(c>0?" · 已写 "+c+" 字":"")+" · 点开看";
        }else if(job!=null){
            int c=job.optInt("chars");
            line=person()+(job.optBoolean("again")?" 正在重新解读":" 正在解读全文")
                +(c>0?" · 已写 "+c+" 字":job.optBoolean("accepted")?" · 正在读原文":" · 正在发送")+" · 点这里看实时稿";
        }else if(readingDone)line="中文解读已写好，已存进文献库 · 点这里阅读";
        else if(unseen!=null)line=person()+" 已回答「"+brief(unseen.optString("q"))+"」 · 点这里查看";
        aiStatus.setVisibility(line==null?View.GONE:View.VISIBLE);
        if(line!=null)aiStatus.setText(line);
    }
    private void statusTapped(){
        JSONObject open=latestWaiting();
        if(open!=null)showAnswer(open);
        else if(paper.optJSONObject("job")!=null||readingDone)openReadingView();
        else if(unseen!=null)showAnswer(unseen);
    }
    private void readingAction(){
        if(paper.optJSONObject("job")!=null||paper.optBoolean("reading")){openReadingView();return;}
        if(!paper.optBoolean("online",true)){hint("Mac 离线，连接后再请"+person()+"解读");return;}
        // The first time says who does it and what it costs. After that one tap is the whole request.
        if(store.getBoolean("ai-reading-ok",false)){requestReading(false);return;}
        new AlertDialog.Builder(getContext()).setTitle("请"+person()+"解读这篇论文？")
            .setMessage(person()+"在 Mac 上通读整篇原文，写成中文解读，存进文献库，手机和 Mac 都能看。\n\n"
                +"使用"+person()+"的 AI 额度，通常几分钟。期间可以继续阅读，进度显示在顶部。")
            .setNegativeButton("取消",null).setPositiveButton("开始解读",(d,i)->{
                store.edit().putBoolean("ai-reading-ok",true).apply();requestReading(false);
            }).show();
    }
    private void redoReading(){
        if(paper.optJSONObject("job")!=null||!paper.optBoolean("reading"))return;
        new AlertDialog.Builder(getContext()).setTitle("请"+person()+"重新解读？")
            .setMessage("通读原文重写一份，写好后替换当前解读。使用"+person()+"的 AI 额度。")
            .setNegativeButton("取消",null).setPositiveButton("重新解读",(d,i)->requestReading(true)).show();
    }
    private void requestReading(boolean again){
        readingDone=false;
        guide.ask(UUID.randomUUID().toString(),0,"reading",again?"again":"","",null);
    }
    private void openReadingView(){
        readingDone=false;
        guide.ask(UUID.randomUUID().toString(),0,"show-reading","","",null);
        dismiss();
    }
    private TextView chip(String text){
        TextView v=label(text,15,CLAY);
        android.graphics.drawable.GradientDrawable bg=new android.graphics.drawable.GradientDrawable();
        bg.setCornerRadius(dp(18));bg.setStroke(dp(1),0xffe2cfc2);bg.setColor(0xfffff6ee);
        v.setBackground(bg);v.setPadding(dp(10),dp(9),dp(10),dp(9));
        return v;
    }
    /** One sheet: tap a topic to ask at once, or type a question. Nothing else to choose. */
    private void askSheet(int n,RectF selection,String memo){askSheet(n,selection,memo,null);}
    /** quote: a paragraph picked by tapping. Its text is the context instead of the page excerpt. */
    private void askSheet(int n,RectF selection,String memo,String quote){
        if(n<0||n>=pdf.getPageCount())return;
        LinearLayout body=new LinearLayout(getContext());body.setOrientation(LinearLayout.VERTICAL);body.setPadding(dp(20),dp(4),dp(20),0);
        TextView where=label((quote!=null&&selection!=null?"第 "+(n+1)+" 页 · 选中的图表":quote!=null?"第 "+(n+1)+" 页 · 选中段落":selection==null?"第 "+(n+1)+" 页":"第 "+(n+1)+" 页 · 框选区域")+" · 由"+person()+"回答，使用其 AI 额度",12,HINT);
        where.setGravity(Gravity.START);where.setPadding(0,0,0,dp(10));body.addView(where);
        if(quote!=null){
            TextView q=label(quote.length()>160?quote.substring(0,159)+"…":quote,13,INK);
            q.setGravity(Gravity.START);q.setBackgroundColor(0xfff6ece2);q.setPadding(dp(10),dp(8),dp(10),dp(8));
            LinearLayout.LayoutParams lp=new LinearLayout.LayoutParams(-1,-2);lp.bottomMargin=dp(10);body.addView(q,lp);
        }
        final AlertDialog[] sheet={null};
        for(int row=0;row<2;row++){
            LinearLayout line=new LinearLayout(getContext());
            for(int col=0;col<2;col++){
                final int k=row*2+col;
                String topic=quote!=null&&k==0?(selection!=null?"讲讲这张图":"讲讲这段"):TOPICS[k];
                TextView c=chip(topic);
                c.setOnClickListener(v->{sheet[0].dismiss();sendAsk(n,selection,memo,topic,quote!=null&&k==0?(selection!=null?FIGURE_PROMPT:"讲清这段话在说什么、为什么这样做，用一个具体例子说明，先给结论。"):PROMPTS[k],k==3&&selection==null&&quote==null,quote);});
                LinearLayout.LayoutParams lp=new LinearLayout.LayoutParams(0,-2,1);
                lp.setMargins(col==0?0:dp(5),0,col==0?dp(5):0,dp(10));line.addView(c,lp);
            }
            body.addView(line);
        }
        EditText question=new EditText(getContext());question.setHint("或者直接问，例如：这里的 τ 指什么？");
        question.setMaxLines(4);question.setFilters(new InputFilter[]{new InputFilter.LengthFilter(600)});
        body.addView(question);
        AlertDialog.Builder b=new AlertDialog.Builder(getContext()).setTitle(selection==null?"问 AI":quote!=null?"问 AI · 这张图":"问 AI · 框选内容").setView(body)
            .setNegativeButton("关闭",null).setPositiveButton("发送",null);
        if(asks.length()>0)b.setNeutralButton("我的提问（"+asks.length()+"）",(d,i)->listAsks());
        sheet[0]=b.create();
        sheet[0].setOnShowListener(d->sheet[0].getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v->{
            String q=question.getText().toString().trim();
            if(q.isEmpty()){hint("点上面的一项，或先写下问题");return;}
            sheet[0].dismiss();
            sendAsk(n,selection,memo,q,q+"\n结合本页原文回答，用中文和 LaTeX，先给结论再解释。",false,quote);
        }));
        sheet[0].show();
    }
    private String priorAnswer(int n){
        for(int i=asks.length()-1;i>=0;i--){JSONObject a=asks.optJSONObject(i);if(a!=null&&a.optInt("page")==n)return a.optString("answer");}
        return null;
    }
    private void sendAsk(int n,RectF selection,String memo,String q,String instruction,boolean whole,String quote){
        String id=UUID.randomUUID().toString();
        JSONObject item=new JSONObject();
        try{
            item.put("id",id).put("q",q).put("page",n).put("at",System.currentTimeMillis()).put("draft","");
            if(quote!=null)item.put("quote",quote);
            if(selection!=null)item.put("box",new JSONArray().put(selection.left).put(selection.top).put(selection.right).put(selection.bottom));
        }catch(JSONException e){return;}
        String prior=priorAnswer(n);
        String text=instruction+(memo.isEmpty()?"":"\n我的批注："+memo.substring(0,Math.min(500,memo.length())))
            +(prior==null||whole||quote!=null?"":"\n上一轮讲解节选（仅供衔接）："+prior.substring(0,Math.min(750,prior.length())))
            +(quote==null?"":(selection!=null?"\n这张图的图注：\n":"\n请专注于下面这段原文：\n")+quote.substring(0,Math.min(1500,quote.length())));
        waiting.put(id,item);
        ui.postDelayed(()->failStudy(id,"30 分钟没有回复，可在"+person()+"的对话中查看"),30*60*1000);
        if(whole)guide.ask(id,0,"reproduce",text,"",null);
        else if(selection==null)guide.ask(id,n+1,"guide",text,quote!=null?"":excerpt,null);
        else sendPage(id,n,text,"请专注于框选内容。",selection);
        showAnswer(item);updateAi();
    }
    /** An answer reads like the paper's 解读: a full page with a bar, the same type and spacing. */
    private void showAnswer(JSONObject item){
        if(shownDialog!=null&&shownDialog.isShowing())shownDialog.dismiss();
        String id=item.optString("id"), answer=item.optString("answer");
        int n=item.optInt("page");
        boolean live=waiting.containsKey(id);
        String draft=item.optString("draft");
        // A reply being written is shown formatted as it arrives, like the finished one: Markdown and formulas.
        String shown=!answer.isEmpty()?answer:!draft.isEmpty()?draft:live?person()+" 正在读第 "+(n+1)+" 页…\n\n回答会在这里逐字出现。可以返回继续阅读，顶部会显示进度。":item.optString("error","没有回答");
        Dialog sheet=new Dialog(getContext(),android.R.style.Theme_Material_Light_NoActionBar);
        LinearLayout root=new LinearLayout(getContext());root.setOrientation(LinearLayout.VERTICAL);root.setBackgroundColor(PAPER);
        LinearLayout bar=new LinearLayout(getContext());bar.setGravity(Gravity.CENTER_VERTICAL);bar.setPadding(dp(4),0,dp(16),0);
        TextView back=label("‹",30,INK);back.setPadding(dp(12),0,dp(12),dp(4));back.setContentDescription("返回");
        back.setOnClickListener(v->sheet.dismiss());bar.addView(back,new LinearLayout.LayoutParams(-2,-1));
        LinearLayout titles=new LinearLayout(getContext());titles.setOrientation(LinearLayout.VERTICAL);
        TextView title=label(brief(item.optString("q")),16,INK);title.setGravity(Gravity.START);title.setSingleLine();
        title.setEllipsize(TextUtils.TruncateAt.END);title.setTypeface(Typeface.DEFAULT_BOLD);titles.addView(title);
        TextView foot=label("第 "+(n+1)+" 页 · "+(live?"回答中 · ":"")+person()+" · 使用其 AI 额度",12,HINT);
        foot.setGravity(Gravity.START);foot.setSingleLine();foot.setEllipsize(TextUtils.TruncateAt.END);titles.addView(foot);
        bar.addView(titles,new LinearLayout.LayoutParams(0,-2,1));
        root.addView(bar,-1,dp(56));
        View rule=new View(getContext());rule.setBackgroundColor(0xffe8dccb);root.addView(rule,-1,1);
        WebView web=null;
        try{web=lesson(shown);root.addView(web,new LinearLayout.LayoutParams(-1,0,1));picture(web,item);}catch(IOException unavailable){}
        shownWeb=live?web:null;
        if(web==null){
            TextView text=label(shown,17,INK);
            text.setGravity(Gravity.START);text.setTextIsSelectable(true);text.setLineSpacing(0,1.35f);text.setPadding(dp(20),dp(12),dp(20),dp(24));
            ScrollView scroll=new ScrollView(getContext());scroll.addView(text);root.addView(scroll,new LinearLayout.LayoutParams(-1,0,1));
            if(live){shownText=text;}
        }
        View rule2=new View(getContext());rule2.setBackgroundColor(0xffe8dccb);root.addView(rule2,-1,1);
        LinearLayout actions=new LinearLayout(getContext());actions.setGravity(Gravity.CENTER_VERTICAL|Gravity.END);actions.setPadding(dp(12),0,dp(12),0);
        if(asks.length()>1||asks.length()==1&&live){
            TextView mine=cardAction(actions,"我的提问",()->{sheet.dismiss();listAsks();});mine.setTextColor(HINT);
            View gap=new View(getContext());actions.addView(gap,new LinearLayout.LayoutParams(0,1,1));
        }
        cardAction(actions,"追问",()->{sheet.dismiss();askSheet(Math.min(n,pdf.getPageCount()-1),null,"");}).setTextSize(16);
        root.addView(actions,-1,dp(52));
        shownAsk=id;
        if(item==unseen)unseen=null;
        final WebView view=web;
        sheet.setContentView(root);
        sheet.getWindow().setLayout(-1,-1);
        sheet.getWindow().setStatusBarColor(PAPER);
        sheet.getWindow().getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR);
        shownDialog=sheet;
        shownDialog.setOnDismissListener(d->{
            if(id.equals(shownAsk)){shownAsk=null;shownText=null;}
            if(shownWeb==view){shownWeb=null;ui.removeCallbacks(liveRender);livePending=false;}
            if(view!=null)view.destroy();
        });
        shownDialog.show();updateAi();
    }
    private void listAsks(){
        if(asks.length()==0){hint("还没有提问。点下方「问 AI」");return;}
        int count=asks.length();
        String[] labels=new String[count];
        for(int i=0;i<count;i++){
            JSONObject a=asks.optJSONObject(count-1-i);
            labels[i]="第 "+(a.optInt("page")+1)+" 页　"+a.optString("q");
        }
        new AlertDialog.Builder(getContext()).setTitle("我的提问").setItems(labels,(d,i)->{
            JSONObject a=asks.optJSONObject(count-1-i);
            if(a.optInt("page")!=index&&a.optInt("page")<pdf.getPageCount())go(a.optInt("page"));
            showAnswer(a);
        }).setNegativeButton("关闭",null).show();
    }
    void draft(String id,String text){
        JSONObject item=waiting.get(id);
        if(item==null||disposed)return;
        try{item.put("draft",text);}catch(JSONException ignored){}
        if(id.equals(shownAsk))showLive(text,false);
        updateAi();
    }
    private void showLive(String text,boolean now){
        if(shownText!=null)shownText.setText(text);
        if(shownWeb==null)return;
        liveText=text;
        if(now){ui.removeCallbacks(liveRender);liveRender.run();}
        else if(!livePending){livePending=true;ui.postDelayed(liveRender,300);}
    }
    void failStudy(String id,String text){
        if(macTapAnswer(id,text,false))return;
        JSONObject item=waiting.remove(id);
        if(item==null||disposed)return;
        try{item.put("error",text);}catch(JSONException ignored){}
        if(id.equals(shownAsk))showLive(text,true);
        updateAi();hint(text);
    }
    void reply(String id,String text){
        if(macTapAnswer(id,text,true))return;
        JSONObject item=waiting.remove(id);
        if(item==null||disposed)return;
        try{item.put("answer",text).remove("draft");asks.put(item);}catch(JSONException ignored){}
        while(asks.length()>60)asks.remove(0);
        persistAsks();
        if(id.equals(shownAsk)&&shownDialog!=null&&shownDialog.isShowing())showAnswer(item);
        else{unseen=item;hint(person()+"已回答「"+brief(item.optString("q"))+"」");}
        updateAi();
    }
    private String assetText(String file) throws IOException {
        try(InputStream in=getContext().getAssets().open(file);ByteArrayOutputStream out=new ByteArrayOutputStream()){
            byte[] buf=new byte[8192];int n;
            while((n=in.read(buf))!=-1)out.write(buf,0,n);
            return out.toString("UTF-8");
        }
    }
    // Isolated renderer: local math and Markdown only, no native JS bridge or network.
    /** Redraws a lesson view; it keeps following the end while the reader has not scrolled up. */
    private void render(WebView w,String text){
        Object[] state=(Object[])w.getTag();
        state[0]=text;
        if(!(Boolean)state[1])return;
        w.evaluateJavascript("(()=>{const e=document.scrollingElement,end=e.scrollTop+innerHeight>=e.scrollHeight-48;"
            +"paint("+JSONObject.quote(text)+");if(end)e.scrollTop=e.scrollHeight;})()",null);
    }
    private void paint(WebView w,boolean whole){
        Object[] state=(Object[])w.getTag();
        if(!(Boolean)state[1])return;
        String pic=state[2]==null?"null":JSONObject.quote((String)state[2]);
        w.evaluateJavascript("paint("+JSONObject.quote((String)state[0])+","+pic+")",null);
    }
    /** The asked figure, drawn from the local PDF, sits at the top of its answer. */
    private void picture(WebView w,JSONObject item){
        JSONArray box=item.optJSONArray("box");
        int n=item.optInt("page");
        if(box==null||box.length()!=4||n<0||n>=pdf.getPageCount())return;
        RectF area=new RectF((float)box.optDouble(0),(float)box.optDouble(1),(float)box.optDouble(2),(float)box.optDouble(3));
        worker.execute(()->{
            String url;
            try(PdfRenderer.Page src=pdf.openPage(n)){
                RectF crop=new RectF(0,0,src.getWidth(),src.getHeight());
                if(!crop.intersect(area))return;
                float scale=Math.min(6f,1100f/crop.width());
                Bitmap img=render(src,Math.max(1,Math.round(crop.width()*scale)),Math.max(1,Math.round(crop.height()*scale)),scale,-crop.left*scale,-crop.top*scale);
                ByteArrayOutputStream stream=new ByteArrayOutputStream();
                img.compress(Bitmap.CompressFormat.JPEG,85,stream);img.recycle();
                url="data:image/jpeg;base64,"+android.util.Base64.encodeToString(stream.toByteArray(),android.util.Base64.NO_WRAP);
            }catch(RuntimeException e){return;}
            ui.post(()->{
                if(disposed||w.getTag()==null)return;
                ((Object[])w.getTag())[2]=url;paint(w,true);
            });
        });
    }
    private WebView lesson(String answer) throws IOException {
        String template=assetText("Transcript.html");
        String nonce=UUID.randomUUID().toString();
        String head=template.substring(0,template.indexOf("<body>")).replace("default-src 'none';","default-src 'none'; script-src 'nonce-"+nonce+"';");
        String code=assetText("remote-math.js")+"\n;"+assetText("remote-markdown.js")+"\n;"+assetText("Transcript.js")
            +"\n;window.paint=(text,pic)=>{const d=document.getElementById('doc'),p=document.getElementById('pic');"
            +"if(pic&&!p.firstChild){const i=document.createElement('img');i.src=pic;i.alt='提问的图';p.appendChild(i);}"
            +"d.replaceChildren(MTMarkdown.markdown(text,false,window.MTRelation));"
            // Transcript.js follows the end on resize until it sees a scroll; an answer opens at its top.
            +"dispatchEvent(new Event('scroll'));};";
        WebView w=new WebView(getContext());
        w.setTag(new Object[]{answer,false,null});
        w.getSettings().setJavaScriptEnabled(true);
        w.getSettings().setBlockNetworkLoads(true);w.getSettings().setAllowFileAccess(false);w.getSettings().setAllowContentAccess(false);
        w.setBackgroundColor(PAPER);
        w.setWebViewClient(new WebViewClient(){
            @Override public boolean shouldOverrideUrlLoading(WebView view,WebResourceRequest req){return true;}
            @Override public void onPageFinished(WebView v,String url){
                Object[] state=(Object[])v.getTag();
                state[1]=true;
                paint(v,true);
            }
        });
        w.loadDataWithBaseURL("https://local.myteam.invalid/",head+"<style>#pic img{display:block;width:100%;height:auto;margin:10px 0 6px;border-radius:8px;border:1px solid #e8dccb;background:#fff}.flow button{display:none}html,body{height:auto!important;overflow:auto!important;background:#fffaf0!important;color:#352f28!important}body{--subtle:#f6ecdb;--line:#e8dccb;padding:6px 20px 40px;display:block!important;font-size:17px;line-height:1.78}.md{overflow-wrap:anywhere}.md>:is(h1,h2,h3):first-child{display:none}.md h1,.md h2{font-size:1.25em;margin:1.4em 0 .5em;line-height:1.4}.md h3{font-size:1.15em;margin:1.4em 0 .5em}.md h4,.md h5,.md h6{font-size:1.05em;margin:1.2em 0 .4em}.md p{margin:.7em 0}ul,ol{padding-left:1.3em;margin:.6em 0}li+li{margin-top:.35em}hr{border:0;border-top:1px solid #e8dccb;margin:1.6em 0}blockquote{margin:1em 0;padding-left:14px;border-left:3px solid #e0cfb3;color:#716456}code{font-size:.88em;background:#f3e9d8;border-radius:4px;padding:.05em .3em}pre{margin:1em -20px;padding:12px 20px;background:#f7efe1;font-size:13px;line-height:1.5;overflow-x:auto}pre code{background:none;padding:0}.math-block{margin:1em 0;overflow-x:auto}math{max-width:100%;overflow-x:auto}</style><body><main hidden></main><button hidden id=\"earlier\"></button><section hidden id=\"live\"></section><div hidden id=\"empty\"></div><div id=\"pic\"></div><div id=\"doc\"></div><script nonce=\""+nonce+"\">"+code+"</script></body></html>","text/html","UTF-8",null);
        return w;
    }
    float[] readingPosition(){return page.position();}
    void continueAt(float[] position){page.restore=position;}
    String topicKey(){return key+".level."+index;}
    private void sendPage(String id,int n,String instruction,String context,RectF selection){
        worker.execute(()->{
            try(PdfRenderer.Page src=pdf.openPage(n)){
                RectF crop=new RectF(0,0,src.getWidth(),src.getHeight());
                if(selection!=null&&!crop.intersect(selection))throw new IllegalArgumentException();
                float scale=Math.min(8f,Math.min(1500f/crop.width(),2000f/crop.height()));
                Bitmap img=render(src,Math.max(1,Math.round(crop.width()*scale)),Math.max(1,Math.round(crop.height()*scale)),scale,-crop.left*scale,-crop.top*scale);
                ByteArrayOutputStream stream=new ByteArrayOutputStream();
                boolean ok=img.compress(Bitmap.CompressFormat.JPEG,88,stream);img.recycle();
                if(!ok||stream.size()>3000000)throw new IllegalArgumentException();
                String picture=Channel.encode(stream.toByteArray());
                ui.post(()->{if(!disposed)guide.ask(id,n+1,"guide",instruction,context,picture);});
            }catch(RuntimeException e){ui.post(()->failStudy(id,"页面截图失败，请缩小框选范围再试。"));}
        });
    }
    private void save(){store.edit().putString(key,notes.toString()).apply();page.invalidate();}
    private void edit(int i,RectF area,int at){
        JSONObject note=i<0?new JSONObject():notes.optJSONObject(i);
        final int n=i<0?at:note.optInt("page");
        EditText input=new EditText(getContext());input.setHint("写下想法，留空只保留标记");
        input.setText(note.optString("text"));input.setMinLines(2);input.setMaxLines(6);
        AlertDialog.Builder b=new AlertDialog.Builder(getContext()).setTitle("第 "+(n+1)+" 页 · 批注")
            .setView(input).setNegativeButton("取消",null).setPositiveButton("保存",(d,k)->{
                try{
                    note.put("text",input.getText().toString().trim());
                    if(i<0){
                        note.put("page",n).put("l",area.left).put("t",area.top).put("r",area.right).put("b",area.bottom);
                        notes.put(note);
                    }
                    save();
                }catch(JSONException e){hint("未能保存批注");}
            });
        RectF selected=i<0?new RectF(area):rect(note);
        b.setNeutralButton("问 AI",(d,k)->askSheet(n,selected,input.getText().toString().trim()));
        if(i>=0)b.setNegativeButton("删除",(d,k)->new AlertDialog.Builder(getContext()).setMessage("删除这条批注？")
            .setNegativeButton("取消",null).setPositiveButton("删除",(dialog,which)->{notes.remove(i);save();}).show());
        b.show();
    }
    private void listNotes(){
        if(notes.length()==0){hint("还没有批注。点下方「批注」，在页面上拖框标出重点");return;}
        String[] labels=new String[notes.length()];
        for(int i=0;i<labels.length;i++){
            JSONObject obj=notes.optJSONObject(i);String text=obj.optString("text");
            labels[i]="第 "+(1+obj.optInt("page"))+" 页　"+(text.isEmpty()?"重点标记":text);
        }
        new AlertDialog.Builder(getContext()).setTitle("我的批注").setItems(labels,(d,i)->{
            JSONObject note=notes.optJSONObject(i);
            if(localVisible)localVisible(false);
            page.reveal(note.optInt("page"),rect(note));
        }).setNegativeButton("关闭",null).show();
    }
    private static RectF rect(JSONObject n){
        return new RectF((float)n.optDouble("l"),(float)n.optDouble("t"),(float)n.optDouble("r"),(float)n.optDouble("b"));
    }
    static Bitmap render(PdfRenderer.Page src,int width,int height,float ratio,float left,float top){
        Bitmap bmp=Bitmap.createBitmap(width,height,Bitmap.Config.ARGB_8888);bmp.eraseColor(Color.WHITE);
        Matrix m=new Matrix();m.setScale(ratio,ratio);m.postTranslate(left,top);
        src.render(bmp,null,m,PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY);return bmp;
    }
    /**
     * All pages in one vertical column. Units: "doc" pixels at zoom 1, where the text area of a
     * page (margins cropped) fills the view width. Screen = doc * z + (tx, ty).
     */
    private final class Surface extends View {
        final Paint ink=new Paint(Paint.ANTI_ALIAS_FLAG|Paint.FILTER_BITMAP_FLAG);
        final Paint white=new Paint(), faint=new Paint(Paint.ANTI_ALIAS_FLAG);
        final ScaleGestureDetector scale;
        final GestureDetector gestures;
        final OverScroller fling;
        boolean ready,marking,dragging,multi;
        int count,markPage=-1,startPage;
        float[] pw,ph,tops;
        float ref=1,cl=0,cr=1,s0=1,z=1,tx,ty;
        RectF area;
        float[] restore;
        int revealPage=-1;RectF revealRect;
        final Map<Integer,float[]> gutters=new HashMap<>();
        final LinkedHashMap<Integer,Bitmap> cache=new LinkedHashMap<>(8,.75f,true);
        final Set<Integer> rendering=new HashSet<>();
        volatile float baseScale;
        volatile int revision,generation,wantLo,wantHi;
        Bitmap patch;float pz,ptx,pty;
        android.animation.ValueAnimator motion;
        Surface(Context c){
            super(c);setBackgroundColor(DESK);
            white.setColor(Color.WHITE);faint.setColor(0xffb7ab9a);faint.setTextAlign(Paint.Align.CENTER);faint.setTextSize(dp(14));
            fling=new OverScroller(c);
            scale=new ScaleGestureDetector(c,new ScaleGestureDetector.SimpleOnScaleGestureListener(){
                @Override public boolean onScale(ScaleGestureDetector d){zoom(z*d.getScaleFactor(),d.getFocusX(),d.getFocusY());return true;}
            });
            scale.setQuickScaleEnabled(false);
            gestures=new GestureDetector(c,new GestureDetector.SimpleOnGestureListener(){
                @Override public boolean onDown(MotionEvent e){return true;}
                @Override public boolean onDoubleTap(MotionEvent e){doubleTap(e.getX(),e.getY());return true;}
                @Override public boolean onScroll(MotionEvent e,MotionEvent f,float dx,float dy){
                    if(!scale.isInProgress()){tx-=dx;ty-=dy;moved();}return true;
                }
                @Override public boolean onFling(MotionEvent a,MotionEvent b,float vx,float vy){
                    if(multi)return true;
                    float[] r=range();
                    fling.fling(Math.round(tx),Math.round(ty),Math.round(vx),Math.round(vy),
                        Math.round(r[0]),Math.round(r[1]),Math.round(r[2]),Math.round(r[3]));
                    postInvalidateOnAnimation();return true;
                }
                @Override public boolean onSingleTapConfirmed(MotionEvent e){
                    if(!ready||disposed)return true;
                    // An open translation closes on any tap outside it, and the tap does nothing else.
                    if(cardOpen()){closeCard();return true;}
                    int p=pageAt(e.getY());
                    if(p>=0){
                        float k=s0*z;float[] q=toPage(p,e.getX(),e.getY());
                        for(int i=notes.length()-1;i>=0;i--){
                            JSONObject n=notes.optJSONObject(i);RectF bounds=rect(n);
                            bounds.inset(-dp(8)/k,-dp(8)/k);
                            if(n.optInt("page")==p&&bounds.contains(q[0],q[1])){edit(i,null,p);return true;}
                        }
                        if(!marking&&tapAt(p,q[0],q[1],k))return true;
                    }
                    int mode=top.getVisibility()==VISIBLE?GONE:VISIBLE;
                    top.setVisibility(mode);bottom.setVisibility(mode);return true;
                }
            });
        }
        // ---- layout ----
        void open(int first){
            startPage=first;
            final int g=generation;
            worker.execute(()->{
                int n=pdf.getPageCount();
                float[] w=new float[n],h=new float[n];
                for(int i=0;i<n;i++){
                    if(disposed)return;
                    try(PdfRenderer.Page src=pdf.openPage(i)){w[i]=src.getWidth();h[i]=src.getHeight();}
                    catch(RuntimeException e){w[i]=612;h[i]=792;}
                }
                float widest=0;for(float v:w)widest=Math.max(widest,v);
                final float r=widest;
                float[] crop=margins(n,r);
                ui.post(()->{
                    if(disposed||g!=generation)return;
                    count=n;pw=w;ph=h;ref=Math.max(1,r);cl=crop[0];cr=crop[1];ready=true;
                    if(getWidth()>0)start();
                });
            });
        }
        /** Shared text margins of the first pages, as fractions of the widest page. Crops only edge stamps, never text. */
        float[] margins(int n,float widest){
            // v2: edge stamps such as arXiv's side line no longer widen the crop.
            String slot=key+".margins2";
            String saved=store.getString(slot,null);
            if(saved!=null){
                String[] v=saved.split(",");
                try{return new float[]{Float.parseFloat(v[0]),Float.parseFloat(v[1])};}catch(RuntimeException ignored){}
            }
            float l=1,r=0;
            for(int i=0;i<Math.min(n,3);i++){
                try(PdfRenderer.Page src=pdf.openPage(i)){
                    float ratio=320f/widest;
                    int bw=Math.max(1,Math.round(src.getWidth()*ratio)),bh=Math.max(1,Math.round(src.getHeight()*ratio));
                    Bitmap b=render(src,bw,bh,ratio,0,0);
                    int[] px=new int[bw*bh];b.getPixels(px,0,bw,0,0,bw,bh);
                    boolean[] ink=new boolean[bw];
                    for(int y=0;y<bh;y++)for(int x=0;x<bw;x++){
                        int c=px[y*bw+x];
                        if(((c>>16&255)+(c>>8&255)+(c&255))<660)ink[x]=true;
                    }
                    b.recycle();
                    int[] span=PageCrop.body(ink);
                    int lo=span==null?bw:span[0],hi=span==null?-1:span[1];
                    float off=(widest-src.getWidth())/2f/widest;
                    if(hi>lo){l=Math.min(l,off+lo/(float)bw*src.getWidth()/widest);r=Math.max(r,off+(hi+1)/(float)bw*src.getWidth()/widest);}
                }catch(RuntimeException ignored){}
            }
            float[] out=r-l>.3f?new float[]{Math.max(0,l-.02f),Math.min(1,r+.02f)}:new float[]{0,1};
            store.edit().putString(slot,out[0]+","+out[1]).apply();
            return out;
        }
        void start(){
            relayout();
            if(restore!=null)apply(restore);else go(startPage);
            restore=null;
        }
        void relayout(){
            if(!ready||getWidth()==0)return;
            s0=getWidth()/((cr-cl)*ref);
            tops=new float[count+1];
            float y=dp(6);
            for(int i=0;i<count;i++){tops[i]=y;y+=ph[i]*s0+dp(8);}
            tops[count]=y;
            float bs=Math.min(s0,2000f/ref);
            if(Math.abs(bs-baseScale)>.01f){baseScale=bs;cache.clear();rendering.clear();generation++;}
            patch=null;
        }
        float left(int i){return ((ref-pw[i])/2f-cl*ref)*s0;}
        float zMin(){return Math.min(1,(cr-cl));}
        /** tx min/max and ty min/max for the current zoom. */
        float[] range(){
            float W=getWidth(),H=getHeight();
            float x0,x1;
            if(z<=1.01f){x0=x1=W/2f-W/2f*z;}
            else{x0=W-(1-cl)*ref*s0*z;x1=cl*ref*s0*z;if(x0>x1)x0=x1=(x0+x1)/2;}
            float y0=Math.min(0,H-tops[count]*z);
            return new float[]{x0,x1,y0,0};
        }
        void clamp(){
            float[] r=range();
            tx=Math.max(r[0],Math.min(r[1],tx));ty=Math.max(r[2],Math.min(r[3],ty));
        }
        String zoomLabel="";
        void moved(){
            if(!ready||tops==null)return;
            clamp();invalidate();revision++;
            ui.removeCallbacks(refine);
            if(z*s0>baseScale*1.08f)ui.postDelayed(refine,140);
            requestPages();
            float y=(getHeight()*.3f-ty)/z;
            int p=0;while(p+1<count&&tops[p+1]<=y)p++;
            pageChanged(p);
            placeCard();
            String label=z>1.05f?"页宽":"栏宽";
            if(!label.equals(zoomLabel)){zoomLabel=label;zoomButton.setText(label);}
        }
        @Override public void computeScroll(){
            if(fling.computeScrollOffset()){tx=fling.getCurrX();ty=fling.getCurrY();moved();postInvalidateOnAnimation();}
        }
        @Override protected void onSizeChanged(int w,int h,int ow,int oh){
            if(!ready||w==0)return;
            if(tops==null){start();return;}
            float[] at=ow>0?position():null;
            relayout();
            if(at!=null)apply(at);else moved();
        }
        // ---- navigation ----
        void go(int n){
            if(!ready||tops==null){startPage=n;return;}
            n=Math.max(0,Math.min(count-1,n));
            fling.forceFinished(true);
            ty=-(tops[n]-dp(6))*z;moved();
        }
        void reveal(int n,RectF r){
            if(!ready||tops==null||n<0||n>=count)return;
            ty=-(tops[n]+r.top*s0)*z+dp(48);
            revealPage=n;revealRect=r;moved();
            ui.postDelayed(()->{revealPage=-1;invalidate();},1600);
        }
        float[] position(){
            if(!ready||tops==null)return null;
            float y=-ty/z;int p=0;while(p+1<count&&tops[p+1]<=y)p++;
            return new float[]{z,p+(y-tops[p])/Math.max(1,ph[p]*s0),(getWidth()/2f-tx)/(z*Math.max(1,getWidth()))};
        }
        void apply(float[] at){
            if(at==null||at.length<3)return;
            int p=Math.max(0,Math.min(count-1,(int)at[1]));
            z=Math.max(zMin(),Math.min(6,at[0]));
            ty=-(tops[p]+(at[1]-p)*ph[p]*s0)*z;
            tx=getWidth()/2f-at[2]*z*getWidth();
            moved();
        }
        void zoom(float target,float fx,float fy){
            float old=z;z=Math.max(zMin(),Math.min(6,target));
            tx=fx+(tx-fx)*z/old;ty=fy+(ty-fy)*z/old;moved();
        }
        void animateTo(float z2,float fx,float fy,Float column){
            if(motion!=null)motion.cancel();
            float z1=z,tx1=tx,ty1=ty;
            // Keep the point under the finger in place, or line up a text column with the left edge.
            float ty2=fy+(ty1-fy)*z2/z1;
            float tx2=column!=null?dp(10)-column*z2:fx+(tx1-fx)*z2/z1;
            motion=android.animation.ValueAnimator.ofFloat(0,1).setDuration(200);
            motion.addUpdateListener(v->{
                float t=(float)v.getAnimatedValue();
                z=z1+(z2-z1)*t;tx=tx1+(tx2-tx1)*t;ty=ty1+(ty2-ty1)*t;moved();
            });
            motion.start();
        }
        /** Column bounds in doc x at zoom 1, or null for a single-column page. */
        float[] column(int p,float docX){
            float[] g=gutters.get(p);
            if(g==null)return null;
            float base=left(p);
            float a=0,b=base+g[0]*pw[p]*s0,c=base+g[1]*pw[p]*s0,d=(cr-cl)*ref*s0;
            return docX<(b+c)/2?new float[]{a,b}:new float[]{c,d};
        }
        void doubleTap(float x,float y){
            if(!ready||tops==null)return;
            if(z>1.05f){animateTo(1,x,y,null);return;}
            int p=pageAt(y);
            float[] col=p<0?null:column(p,(x-tx)/z);
            if(col==null){animateTo(2.2f,x,y,null);return;}
            float target=(getWidth()-dp(20))/(col[1]-col[0]);
            animateTo(Math.min(6,target),x,y,col[0]);
        }
        void toggleZoom(){
            if(!ready||tops==null)return;
            if(z>1.05f){animateTo(1,getWidth()/2f,getHeight()/3f,null);return;}
            float y=getHeight()/3f;int p=Math.max(0,pageAt(y));
            float[] col=column(p,0);
            if(col==null){animateTo(2f,0,y,null);hint("这一页不是双栏，放大到 2 倍");return;}
            animateTo(Math.min(6,(getWidth()-dp(20))/(col[1]-col[0])),0,y,col[0]);
        }
        int pageAt(float sy){
            if(!ready||tops==null)return -1;
            float y=(sy-ty)/z;
            for(int i=0;i<count;i++)if(y>=tops[i]&&y<tops[i]+ph[i]*s0)return i;
            return -1;
        }
        float[] toPage(int p,float sx,float sy){
            float k=s0*z;
            float x=(sx-(left(p)*z+tx))/k,y=(sy-(tops[p]*z+ty))/k;
            return new float[]{Math.max(0,Math.min(pw[p],x)),Math.max(0,Math.min(ph[p],y))};
        }
        // ---- rendering ----
        void requestPages(){
            float H=getHeight();
            int lo=-1,hi=-1;
            for(int i=0;i<count;i++){
                float t=tops[i]*z+ty,b=(tops[i]+ph[i]*s0)*z+ty;
                if(b>=-H*.6f&&t<=H*1.6f){if(lo<0)lo=i;hi=i;}
            }
            if(lo<0)return;
            wantLo=lo;wantHi=hi;
            int current=Math.max(lo,Math.min(hi,index));
            List<Integer> order=new ArrayList<>();
            order.add(current);
            for(int d=1;current-d>=lo||current+d<=hi;d++){if(current+d<=hi)order.add(current+d);if(current-d>=lo)order.add(current-d);}
            for(int i:order){
                if(cache.containsKey(i)||rendering.contains(i))continue;
                rendering.add(i);
                final int g=generation;final float bs=baseScale;
                worker.execute(()->{
                    if(disposed||g!=generation||i<wantLo-1||i>wantHi+1){ui.post(()->rendering.remove(i));return;}
                    try(PdfRenderer.Page src=pdf.openPage(i)){
                        Bitmap b=render(src,Math.max(1,Math.round(src.getWidth()*bs)),Math.max(1,Math.round(src.getHeight()*bs)),bs,0,0);
                        float[] gut=gutter(b,src.getWidth());
                        ui.post(()->{
                            rendering.remove(i);
                            if(disposed||g!=generation)return;
                            cache.put(i,b);if(gut!=null)gutters.put(i,gut);
                            while(cache.size()>5){
                                Integer old=null;
                                for(Integer k:cache.keySet())if(k<wantLo||k>wantHi){old=k;break;}
                                if(old==null)break;
                                cache.remove(old);
                            }
                            invalidate();
                        });
                    }catch(RuntimeException e){ui.post(()->rendering.remove(i));}
                });
            }
        }
        /** A clear vertical gap near the middle of the text body means two columns: {left end, right start}. */
        float[] gutter(Bitmap b,float width){
            int w=b.getWidth(),h=b.getHeight();
            int[] ink=new int[w];int[] row=new int[w];int rows=0;
            for(int y=h/5;y<h*9/10;y+=3){
                b.getPixels(row,0,w,0,y,w,1);rows++;
                for(int x=0;x<w;x++){int c=row[x];if(((c>>16&255)+(c>>8&255)+(c&255))<600)ink[x]++;}
            }
            float off=(ref-width)/2f;
            int a=Math.round(((cl*ref-off)/width+(cr-cl)*ref/width*.38f)*w),z2=Math.round(((cl*ref-off)/width+(cr-cl)*ref/width*.62f)*w);
            a=Math.max(0,a);z2=Math.min(w-1,z2);
            int best=0,start=-1,run=0,from=-1;
            for(int x=a;x<=z2;x++){
                if(ink[x]<=rows/200){if(run==0)from=x;run++;if(run>best){best=run;start=from;}}
                else run=0;
            }
            if(start<0||best<w*.01f)return null;
            // Both sides must hold text, or it is a centred figure.
            int leftInk=0,rightInk=0;
            for(int x=0;x<start;x++)leftInk+=ink[x];
            for(int x=start+best;x<w;x++)rightInk+=ink[x];
            if(leftInk<rows*2||rightInk<rows*2)return null;
            return new float[]{start/(float)w,(start+best)/(float)w};
        }
        /** Sharp pixels for the visible area once zoom exceeds the cached pages. */
        final Runnable refine=()->{
            if(!ready||tops==null||disposed||getWidth()==0||getHeight()==0)return;
            final int rev=revision,W=getWidth(),H=getHeight();
            final float zz=z,x0=tx,y0=ty,k=s0*z;
            final List<float[]> parts=new ArrayList<>();
            for(int i=0;i<count;i++){
                float L=left(i)*zz+x0,T=tops[i]*zz+y0,R=L+pw[i]*k,B=T+ph[i]*k;
                if(B<0||T>H||R<0||L>W)continue;
                parts.add(new float[]{i,L,T,R,B});
            }
            worker.execute(()->{
                if(rev!=revision||disposed)return;
                Bitmap out=Bitmap.createBitmap(W,H,Bitmap.Config.ARGB_8888);
                Canvas cv=new Canvas(out);
                for(float[] part:parts){
                    if(rev!=revision)return;
                    Rect clip=new Rect(Math.max(0,(int)part[1]),Math.max(0,(int)part[2]),Math.min(W,(int)Math.ceil(part[3])),Math.min(H,(int)Math.ceil(part[4])));
                    if(clip.isEmpty())continue;
                    cv.drawRect(clip,white);
                    try(PdfRenderer.Page src=pdf.openPage((int)part[0])){
                        Matrix m=new Matrix();m.setScale(k,k);m.postTranslate(part[1],part[2]);
                        src.render(out,clip,m,PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY);
                    }catch(RuntimeException e){return;}
                }
                ui.post(()->{if(!disposed&&revision==rev){patch=out;pz=zz;ptx=x0;pty=y0;invalidate();}});
            });
        };
        @Override protected void onDraw(Canvas c){
            if(!ready||tops==null)return;
            float H=getHeight(),k=s0*z;
            RectF r=new RectF();
            for(int i=0;i<count;i++){
                float T=tops[i]*z+ty,B=T+ph[i]*k;
                if(B<0||T>H)continue;
                float L=left(i)*z+tx;r.set(L,T,L+pw[i]*k,B);
                c.drawRect(r,white);
                Bitmap b=cache.get(i);
                if(b!=null)c.drawBitmap(b,null,r,ink);
                else c.drawText("第 "+(i+1)+" 页",r.centerX(),Math.max(T,0)+Math.min(B-Math.max(T,0),H)/2,faint);
            }
            if(patch!=null&&z*s0>baseScale*1.08f){
                c.save();c.translate(tx,ty);c.scale(z/pz,z/pz);c.translate(-ptx,-pty);
                c.drawBitmap(patch,0,0,ink);c.restore();
            }
            for(int i=0;i<notes.length();i++){
                JSONObject note=notes.optJSONObject(i);int p=note.optInt("page");
                if(p>=0&&p<count)drawOnPage(c,p,rect(note),p==revealPage&&rect(note).equals(revealRect));
            }
            if(area!=null&&markPage>=0)drawOnPage(c,markPage,area,false);
            if(tapBox!=null&&tapPage>=0&&tapPage<count){
                float pad=3;
                drawTap(c,tapPage,new RectF(tapBox.l-pad,tapBox.t-pad,tapBox.r+pad,tapBox.b+pad));
            }
        }
        void drawTap(Canvas c,int p,RectF box){
            float k=s0*z,T=tops[p]*z+ty;
            c.save();c.translate(left(p)*z+tx,T);c.scale(k,k);
            ink.setColor(0x2ea3492e);c.drawRoundRect(box,3,3,ink);
            ink.setColor(CLAY);ink.setStyle(Paint.Style.STROKE);ink.setStrokeWidth(1.5f*getResources().getDisplayMetrics().density/k);
            c.drawRoundRect(box,3,3,ink);ink.setStyle(Paint.Style.FILL);ink.setColor(Color.BLACK);
            c.restore();
        }
        /** The part of an area that holds ink on the rendered page, so a figure is highlighted tightly;
         *  null when it is blank. Without a rendered page the area is kept as it is. */
        TextBlocks.Box ink(int p,TextBlocks.Box a){
            Bitmap bmp=cache.get(p);
            if(bmp==null||bmp.isRecycled()||pw[p]<=0||ph[p]<=0)return a;
            float sx=bmp.getWidth()/pw[p],sy=bmp.getHeight()/ph[p];
            int x0=Math.max(0,(int)(a.l*sx)),y0=Math.max(0,(int)(a.t*sy)),x1=Math.min(bmp.getWidth(),(int)Math.ceil(a.r*sx)),y1=Math.min(bmp.getHeight(),(int)Math.ceil(a.b*sy));
            int w=x1-x0,h=y1-y0;
            if(w<4||h<4)return null;
            int[] px=new int[w*h];
            bmp.getPixels(px,0,w,x0,y0,w,h);
            int[] rows=new int[h],cols=new int[w];
            for(int y=0;y<h;y++)for(int x=0;x<w;x++){
                int c=px[y*w+x];
                int lum=((c>>16&255)*3+(c>>8&255)*6+(c&255))/10;
                if(lum<225){rows[y]++;cols[x]++;}
            }
            int t=0,b=h-1,l=0,r=w-1;
            while(t<h&&rows[t]<2)t++;
            while(b>t&&rows[b]<2)b--;
            while(l<w&&cols[l]<2)l++;
            while(r>l&&cols[r]<2)r--;
            if(t>=h||l>=w||b-t<3||r-l<3)return null;
            float pad=2;
            return new TextBlocks.Box(Math.max(a.l,(x0+l)/sx-pad),Math.max(a.t,(y0+t)/sy-pad),Math.min(a.r,(x0+r+1)/sx+pad),Math.min(a.b,(y0+b+1)/sy+pad),a.text);
        }
        /** Zooms so an area of a page fills the screen, centred. */
        void showArea(int p,TextBlocks.Box b){
            if(!ready||tops==null)return;
            float W=getWidth(),H=getHeight(),bw=b.width()*s0,bh=b.height()*s0;
            float z2=Math.max(1,Math.min(6,Math.min((W-dp(16))/bw,H*.85f/bh)));
            float X=left(p)+b.l*s0,Y=tops[p]+b.t*s0;
            float tx2=(W-bw*z2)/2-X*z2,ty2=(H-bh*z2)/2-Y*z2;
            if(motion!=null)motion.cancel();
            float z1=z,tx1=tx,ty1=ty;
            motion=android.animation.ValueAnimator.ofFloat(0,1).setDuration(220);
            motion.addUpdateListener(v->{
                float t=(float)v.getAnimatedValue();
                z=z1+(z2-z1)*t;tx=tx1+(tx2-tx1)*t;ty=ty1+(ty2-ty1)*t;moved();
            });
            motion.start();
        }
        /** left, top, right, bottom on screen of a box in page points. */
        float[] onScreen(int p,TextBlocks.Box b){
            float k=s0*z,L=left(p)*z+tx,T=tops[p]*z+ty;
            return new float[]{L+b.l*k,T+b.t*k,L+b.r*k,T+b.b*k};
        }
        void drawOnPage(Canvas c,int p,RectF box,boolean strong){
            float k=s0*z,T=tops[p]*z+ty;
            if(T>getHeight()||T+ph[p]*k<0)return;
            c.save();c.translate(left(p)*z+tx,T);c.scale(k,k);
            ink.setColor(strong?0x88ffc246:0x44ffc246);c.drawRect(box,ink);
            ink.setColor(0xffae552b);ink.setStyle(Paint.Style.STROKE);ink.setStrokeWidth(dp(strong?2:1)/k);
            c.drawRect(box,ink);ink.setStyle(Paint.Style.FILL);ink.setColor(Color.BLACK);
            c.restore();
        }
        @Override public boolean onTouchEvent(MotionEvent e){
            if(!ready||tops==null)return true;
            int a=e.getActionMasked();
            if(a==MotionEvent.ACTION_DOWN){multi=false;fling.forceFinished(true);if(motion!=null)motion.cancel();}
            if(e.getPointerCount()>1)multi=true;
            if(marking&&!multi){
                if(a==MotionEvent.ACTION_DOWN){
                    markPage=pageAt(e.getY());
                    if(markPage<0)return true;
                    float[] q=toPage(markPage,e.getX(),e.getY());
                    area=new RectF(q[0],q[1],q[0],q[1]);dragging=true;
                }
                if(dragging&&markPage>=0){float[] q=toPage(markPage,e.getX(),e.getY());area.right=q[0];area.bottom=q[1];}
                if(a==MotionEvent.ACTION_CANCEL){area=null;dragging=false;}
                if(a==MotionEvent.ACTION_UP&&dragging){
                    area.sort();float k=s0*z;
                    if(area.width()<dp(12)/k)area.inset(-dp(7)/k,0);
                    if(area.height()<dp(12)/k)area.inset(0,-dp(7)/k);
                    RectF chosen=new RectF(area);int p=markPage;
                    dragging=false;setMarking(false);
                    edit(-1,chosen,p);
                }
                invalidate();return true;
            }
            if(marking&&multi&&dragging){area=null;dragging=false;}
            scale.onTouchEvent(e);gestures.onTouchEvent(e);return true;
        }
    }
}
