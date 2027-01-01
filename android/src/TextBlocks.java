package sale.myteam.android;

import java.util.ArrayList;
import java.util.List;

/**
 * Paragraph blocks of a PDF page, from Pdfium's character boxes, in PDF points (y down).
 * Plain Java so it runs in unit tests. PocketPage uses it for offline translation and the
 * reader for tap-to-translate, so a block's index is the same in both and cached page
 * translations serve taps.
 *
 * Characters become lines; a line ends at a newline, a jump back left, a wide gap (the next
 * column) or a baseline change. Lines join into a paragraph when they are close below, start
 * at the same left edge and have the same size. Two columns therefore stay apart, and a
 * caption or heading starts its own block. Lines with formulas, links or e-mail addresses
 * are never translated and break the paragraph. References end the page.
 */
final class TextBlocks {
    private TextBlocks(){}

    static final class Box {
        float l,t,r,b;
        String text;
        final float h;
        int rows=1;
        Box(float l,float t,float r,float b,String text){this.l=l;this.t=t;this.r=r;this.b=b;this.text=text;h=b-t;}
        float width(){return r-l;}
        float height(){return b-t;}
        boolean contains(Box o){return l<r&&t<b&&l<=o.l&&t<=o.t&&r>=o.r&&b>=o.b;}
        boolean intersects(Box o){return l<o.r&&o.l<r&&t<o.b&&o.t<b;}
        void union(Box o){l=Math.min(l,o.l);t=Math.min(t,o.t);r=Math.max(r,o.r);b=Math.max(b,o.b);}
    }

    /** Running bounds with RectF's rules: empty boxes are ignored. */
    private static final class Bounds {
        float l,t,r,b;
        boolean empty(){return l>=r||t>=b;}
        void clear(){l=t=r=b=0;}
        void add(float x,float y,float x2,float y2){
            if(!(x<x2&&y<y2))return;
            if(empty()){l=x;t=y;r=x2;b=y2;}
            else{l=Math.min(l,x);t=Math.min(t,y);r=Math.max(r,x2);b=Math.max(b,y2);}
        }
        float height(){return b-t;}
        float centerY(){return (t+b)/2;}
    }

    private static void line(List<Box> lines,Bounds box,StringBuilder data){
        String s=data.toString().trim().replaceAll("\\s+"," ");
        data.setLength(0);
        if(s.length()<2||box.height()<5||box.r-box.l<10)return;
        lines.add(new Box(box.l,box.t,box.r,box.b,s));
    }

    /** chars: code, left, top, right, bottom per character, in page order. */
    static List<Box> lines(float[] chars){
        List<Box> lines=new ArrayList<>();
        Bounds rect=new Bounds();
        StringBuilder data=new StringBuilder();
        for(int i=0;i+4<chars.length;i+=5){
            int code=(int)chars[i];
            if(code==32){if(data.length()!=0)data.append(' ');continue;}
            float x=chars[i+1],y=chars[i+2],r=chars[i+3],b=chars[i+4];
            if(code==10||code==13||(!rect.empty()&&(x<rect.l-2||x-rect.r>rect.height()*1.55f||
                    Math.abs((b+y)/2-rect.centerY())>rect.height()*.92f))){
                line(lines,rect,data);rect.clear();
            }
            if(code==10||code==13)continue;
            if(!rect.empty()&&x-rect.r>rect.height()*.24f)data.append(' ');
            rect.add(x,y,r,b);data.appendCodePoint(code);
        }
        line(lines,rect,data);
        return lines;
    }

    /** A line that is mostly math, a link or an address: not translated. */
    static boolean skipped(String text){
        return !text.matches("(?s).*[A-Za-z]{3,}.*")||text.contains("∑")||text.matches(".*(=|∫|∏|https?://|@).*");
    }

    private static final String HEADING="^\\d+(\\.\\d+)*\\.?\\s+[A-Z].{0,70}$", CAPTION="(?i)^(fig\\.?|figure|table|algorithm)\\s*\\d+.*";
    /** The offline translator's grouping. Its cached page translations are indexed by these blocks: keep it as is. */
    static List<Box> paragraphs(List<Box> lines){return paragraphs(lines,false);}
    /** strict, for taps: a numbered heading ends its block and a caption starts one. Sizes keep the loose
     *  tolerance: Pdfium's glyph boxes are tight, so a line without tall letters measures smaller. */
    static List<Box> paragraphs(List<Box> lines,boolean strict){
        List<Box> blocks=new ArrayList<>();
        Box last=null;
        // Rows are merged in place, exactly as the offline translator always did: the cached
        // translations of a page are indexed by these blocks.
        for(Box row:lines){
            String text=row.text;
            if(text.matches("(?i)^(references|bibliography)\\s*$"))break;
            if(skipped(text)){last=null;continue;}
            float gap=last==null?0:row.t-last.b;
            if(last!=null&&gap>=-1&&gap<last.h*.95f&&
                Math.abs(last.l-row.l)<last.h*1.65f&&
                Math.abs(row.h-last.h)<last.h*.37f&&
                !(strict&&(last.text.matches(HEADING)||text.matches(CAPTION)))&&
                last.text.length()+text.length()<650&&!(last.text.length()>310&&last.text.matches(".*[.?!]$"))&&!text.matches("^\\d+\\.?\\s+[A-Z].*")){
                last.text=(last.text.endsWith("-")?last.text.substring(0,last.text.length()-1):last.text+" ")+text;
                last.union(row);last.rows++;
            } else {
                last=row;blocks.add(row);
            }
        }
        List<Box> valid=new ArrayList<>();
        for(Box block:blocks) {
            if(block.h<7||(block.width()<100&&block.height()<11)||block.text.matches(".*(University|Institute of Technology|Work done during).*"))continue;
            if(block.text.length()<20&&!block.text.matches("(?i)^(abstract|\\d+(\\.\\d+)*\\s+.*)$"))continue;
            boolean overlaps=false;
            for(Box row:lines){
                if(row==block||block.contains(row))continue;
                if(block.intersects(row)){overlaps=true;break;}
            }
            if(!overlaps)valid.add(block);
        }
        return valid;
    }

    static List<Box> extract(float[] chars){return paragraphs(lines(chars));}
    /** The blocks a tap can pick: the same lines, grouped strictly. */
    static List<Box> tappable(float[] chars){return paragraphs(lines(chars),true);}

    // ---- Figures ----
    // A tap on a figure or table picks the area its caption belongs to, the way pdffigures2 proposes
    // figure regions (ideas only): the caption, then the space next to it up to the nearest body text.
    static final class Figure {
        final Box area;final int caption;
        Figure(Box area,int caption){this.area=area;this.caption=caption;}
    }
    private static final String TABLE="(?i)^(table|algorithm)\\s*\\d+.*";
    /** The body text's line height: the median first-line height of real paragraphs. */
    static float bodyHeight(List<Box> blocks){
        List<Float> hs=new ArrayList<>();
        for(Box b:blocks)if(b.rows>=3&&!b.text.matches(CAPTION))hs.add(b.h);
        if(hs.isEmpty())for(Box b:blocks)if(b.text.length()>=100&&!b.text.matches(CAPTION))hs.add(b.h);
        if(hs.isEmpty())return 0;
        java.util.Collections.sort(hs);
        return hs.get(hs.size()/2);
    }
    /** Text that ends a figure: a paragraph at body size, a long run of text, a larger heading, another caption. */
    static boolean bodyText(Box b,float body){
        if(b.text.matches(CAPTION))return true;
        if(b.text.length()>=150)return true;
        if(body<=0)return b.text.length()>=60;
        if(b.text.length()>=60&&Math.abs(b.h-body)<=body*.2f)return true;
        return b.h>body*1.25f&&b.text.length()>=8;
    }
    /** The figure or table area under a tap, from the page's tappable blocks; null for none.
     *  The area spans the caption's column. The reader trims it to the ink it really holds. */
    static Figure figure(List<Box> blocks,float x,float y){
        float body=bodyHeight(blocks);
        float left=Float.MAX_VALUE,right=-Float.MAX_VALUE;
        for(Box b:blocks)if(bodyText(b,body)&&!b.text.matches(CAPTION)){left=Math.min(left,b.l);right=Math.max(right,b.r);}
        Figure best=null;float distance=Float.MAX_VALUE;
        for(int i=0;i<blocks.size();i++){
            Box c=blocks.get(i);
            if(!c.text.matches(CAPTION))continue;
            float l=left,r=right;
            if(l>r){l=c.l;r=c.r;}
            float mid=(l+r)/2;
            if(c.r<=mid+4){r=Math.max(c.r,mid);l=Math.min(l,c.l);}
            else if(c.l>=mid-4){l=Math.min(c.l,mid);r=Math.max(r,c.r);}
            else{l=Math.min(l,c.l);r=Math.max(r,c.r);}
            if(x<l-6||x>r+6)continue;
            // Figures sit above their captions; tables and algorithms below theirs.
            boolean topCaption=c.text.matches(TABLE);
            boolean above=y<c.t&&!topCaption, below=y>c.b&&topCaption;
            if(!above&&!below)continue;
            float near=above?c.t:c.b, far=above?0:Float.MAX_VALUE;
            boolean blocked=false;
            for(int j=0;j<blocks.size()&&!blocked;j++){
                Box o=blocks.get(j);
                if(j==i||Math.min(o.r,r)-Math.max(o.l,l)<Math.min(o.width(),r-l)*.3f)continue;
                boolean between=above?o.t>=y&&o.b<=c.t+1:o.b<=y&&o.t>=c.b-1;
                boolean inside=o.t<=y&&y<=o.b&&x>=o.l&&x<=o.r;
                if(!bodyText(o,body))continue;
                if(between||inside){blocked=true;break;}
                if(above&&o.b<=y)far=Math.max(far,o.b);
                if(!above&&o.t>=y)far=Math.min(far,o.t);
            }
            if(blocked)continue;
            if(!above&&far==Float.MAX_VALUE)far=c.b+600;
            Box area=above?new Box(l,far+1,r,c.t-1,c.text):new Box(l,c.b+1,r,far-1,c.text);
            if(area.height()<20)continue;
            float d=above?c.t-y:y-c.b;
            if(d<distance){distance=d;best=new Figure(area,i);}
        }
        return best;
    }

    /** The block under a tap, the smallest one when they nest; -1 for none. slop widens each box. */
    static int hit(List<Box> blocks,float x,float y,float slop){
        int best=-1;float area=Float.MAX_VALUE;
        for(int i=0;i<blocks.size();i++){
            Box b=blocks.get(i);
            if(x<b.l-slop||x>b.r+slop||y<b.t-slop||y>b.b+slop)continue;
            float a=b.width()*b.height();
            if(a<area){area=a;best=i;}
        }
        return best;
    }
}
