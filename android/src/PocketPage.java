package sale.myteam.android;

import android.graphics.*;
import android.text.*;
import java.util.*;
import org.json.*;

/** Blocks live in PDF points. The original page and ink keep the same transform. */
final class PocketPage {
    static final class Block {
        final RectF box;
        final float height;
        String text;
        Block(RectF r,String t,float h){box=r;text=t;height=h;}
    }
    /** Pdfium is not thread-safe: the offline job and tap-to-translate read glyphs one at a time. */
    static float[] glyphs(byte[] pdf,int page){synchronized(PocketMT.class){return PocketMT.glyphs(pdf,page);}}
    /** Paragraph blocks of a page. The grouping is in TextBlocks, shared with tap-to-translate. */
    static List<Block> extract(byte[] pdf,int page) {
        List<Block> out=new ArrayList<>();
        for(TextBlocks.Box b:TextBlocks.extract(glyphs(pdf,page)))out.add(new Block(new RectF(b.l,b.t,b.r,b.b),b.text,b.h));
        return out;
    }
    private static final class Label {
        final float x,y;
        final StaticLayout layout;
        Label(Block b,String text) {
            x=b.box.left;y=b.box.top;
            TextPaint paint=new TextPaint(Paint.ANTI_ALIAS_FLAG);
            paint.setColor(0xff24211b);
            float size=b.height*4.25f;
            StaticLayout test;
            do {
                paint.setTextSize(size);
                test=StaticLayout.Builder.obtain(text,0,text.length(),paint,Math.max(1,(int)(4*b.box.width())))
                    .setIncludePad(false).setLineSpacing(0,1.02f).build();
                size-=1;
            }while(test.getHeight()>4*b.box.height()&&size>=b.height*2.2f);
            layout=test;
        }
    }
    private List<Label> labels;
    private final Paint paper=new Paint();
    private final List<RectF> rects=new ArrayList<>();
    private final List<Block> blocks;
    private final JSONArray words;
    PocketPage(List<Block> blocks,JSONArray words){
        this.blocks=blocks;this.words=words;
        paper.setColor(Color.WHITE);
    }
    /** Translated blocks. Links, menus and symbol rows always keep the original. */
    int size(){
        int n=0;
        for(int i=0;i<blocks.size();i++)if(!translation(i).isEmpty())n++;
        return n;
    }
    String translation(int i){
        String text=words.optString(i,"");
        return text.isEmpty()||i>=blocks.size()?"":PaperTerms.tidy(blocks.get(i).text,text);
    }
    /** Source and translation of each block in reading order, for the text view. */
    List<String[]> pairs(){
        List<String[]> rows=new ArrayList<>();
        for(int i=0;i<blocks.size();i++)rows.add(new String[]{blocks.get(i).text,translation(i)});
        return rows;
    }
    /** Overlay on the page image. Kept for the on-device probe; the reader shows text instead. */
    void draw(Canvas canvas) {
        if(labels==null){
            labels=new ArrayList<>();
            for(int i=0;i<blocks.size();i++){
                String text=translation(i);
                if(text.isEmpty())continue;
                Block b=blocks.get(i);
                Label l=new Label(b,text);
                if(l.layout.getHeight()>4*b.box.height())continue;
                labels.add(l);rects.add(b.box);
            }
        }
        for(int i=0;i<labels.size();i++){
            Label l=labels.get(i);
            RectF r=rects.get(i);
            canvas.drawRect(r.left-.45f,r.top-.45f,r.right+.45f,r.bottom+.45f,paper);
            canvas.save();canvas.translate(l.x,l.y);canvas.scale(.25f,.25f);
            l.layout.draw(canvas);canvas.restore();
        }
    }
}
