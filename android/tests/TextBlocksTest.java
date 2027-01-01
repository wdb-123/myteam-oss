package sale.myteam.android;

import java.util.ArrayList;
import java.util.List;

/** Block detection for tap-to-translate and offline translation, from synthetic Pdfium glyph streams. */
public final class TextBlocksTest {
    private static final List<Float> glyphs=new ArrayList<>();
    /** One printed line: 5 pt per character, 10 pt high, then a newline. */
    private static void line(String text,float x,float y){line(text,x,y,10);}
    private static void line(String text,float x,float y,float size){
        float w=size/2;
        for(int i=0;i<text.length();i++){
            char c=text.charAt(i);
            add(c,x+i*w,y,x+i*w+(c==' '?0:w*.9f),y+size);
        }
        add('\n',0,0,0,0);
    }
    private static void add(int code,float l,float t,float r,float b){glyphs.add((float)code);glyphs.add(l);glyphs.add(t);glyphs.add(r);glyphs.add(b);}
    private static float[] page(){float[] out=new float[glyphs.size()];for(int i=0;i<out.length;i++)out[i]=glyphs.get(i);glyphs.clear();return out;}
    private static void check(boolean ok,String what){if(!ok)throw new AssertionError(what);}

    public static void main(String[] args){
        // Two columns: Pdfium returns the left column, then the right one.
        String a1="Robot manipulation is inherently partially obser-",a2="vable: similar observations may require different",a3="actions depending on interaction history.";
        String b1="We present a lightweight memory adaptation",b2="framework that strengthens memory learning",b3="through supervision of future features.";
        line(a1,40,100);line(a2,40,112);line(a3,40,124);
        line(b1,320,100);line(b2,320,112);line(b3,320,124);
        // A caption after a gap, an equation, a link, then another paragraph in the left column.
        line("Figure 2: Overview of the memory supervision branches.",40,170);
        line("Then the loss is L = sum of the two branch terms",40,200);
        line("Code is available at https://example.com/r3m-wam",40,212);
        line("The objective pairs denoising with prediction so that",40,240);
        line("the memory keeps history which changes the action.",40,252);
        line("References",40,300);
        line("[1] Some cited paper that must not be translated at all.",40,312);
        float[] first=page();
        List<TextBlocks.Box> blocks=TextBlocks.tappable(first);
        check(TextBlocks.extract(first).size()==blocks.size(),"both groupings agree on a plain page");
        check(blocks.size()==4,"two columns, a caption and the last paragraph: "+blocks.size());
        TextBlocks.Box left=blocks.get(0),right=blocks.get(1),caption=blocks.get(2),last=blocks.get(3);
        check(left.text.startsWith("Robot manipulation is inherently partially observable: similar"),"hyphen joined: "+left.text);
        check(left.text.endsWith("interaction history."),"three lines merged: "+left.text);
        check(left.r<300&&right.l>=320,"columns stay apart");
        check(right.text.equals(b1+" "+b2+" "+b3),"right column: "+right.text);
        check(caption.text.startsWith("Figure 2:"),"caption is its own block: "+caption.text);
        check(last.text.startsWith("The objective")&&!last.text.contains("https")&&!last.text.contains("L = "),"formula and link are not translated: "+last.text);
        for(TextBlocks.Box b:blocks)check(!b.text.contains("cited paper"),"references end the page");
        // A tap lands on the block under the finger, with a little slop; margins hit nothing.
        check(TextBlocks.hit(blocks,350,118,3)==1,"tap in the right column");
        check(TextBlocks.hit(blocks,60,98,3)==0,"tap just above the first line");
        check(TextBlocks.hit(blocks,300,118,3)==-1,"tap in the gutter");
        check(TextBlocks.hit(blocks,60,206,3)==-1,"tap on the equation");
        // Lines of another size do not join, so a heading stays apart from its paragraph.
        line("3 Method",40,100,14);
        line("We describe the architecture used in all experiments here.",40,118);
        line("It has three modules that are trained end to end jointly.",40,130);
        float[] headedPage=page();
        List<TextBlocks.Box> headed=TextBlocks.tappable(headedPage);
        check(headed.size()==2&&headed.get(0).text.equals("3 Method"),"heading apart for taps: "+headed.size());
        check(TextBlocks.extract(headedPage).size()==1,"the offline translator's grouping is unchanged (its cache is indexed by block)");
        // A caption right under a figure's last text line starts its own block for taps.
        line("the gripper closes after contact and the arm lifts the cup",40,100);
        line("Figure 3: Success rates on the four real-robot tasks shown.",40,112);
        List<TextBlocks.Box> captioned=TextBlocks.tappable(page());
        check(captioned.size()==2&&captioned.get(1).text.startsWith("Figure 3:"),"caption apart: "+captioned.size());
        check(TextBlocks.skipped("∑ x_i")&&TextBlocks.skipped("a = b + c")&&TextBlocks.skipped("mail me@lab.org")&&!TextBlocks.skipped("Plain sentence here"),"skip rules");
        // Figures: a tap between body text and a caption picks the figure, in the caption's column.
        String body1="Memory supervision keeps track of the history.";
        line(body1,40,60);line("A second line keeps the paragraph long enough",40,72);line("and a third line closes it above the figure.",40,84);
        line("gripper",80,120,7);line("place at center",160,150,7);
        line("Figure 4: Rollouts of the memory policy.",40,200);
        line("The right column holds body text beside it,",320,60);
        line("it continues for a few more lines so that it",320,72);
        line("counts as body text, ending well above it.",320,84);
        line("Table 2: Success rates.",320,220);
        line("method   ours   base",330,240,7);line("cup      0.9    0.4",330,252,7);
        line("After the table the text goes on with all the",320,300);
        line("discussion, more than one line to be body",320,312);
        line("text, and a third line at the same size.",320,324);
        List<TextBlocks.Box> fig=TextBlocks.tappable(page());
        TextBlocks.Figure f=TextBlocks.figure(fig,120,140);
        check(f!=null&&f.area.t>=90&&f.area.t<100&&f.area.b<200&&f.area.b>190,"figure between paragraph and caption: "+(f==null?null:f.area.t+".."+f.area.b));
        check(fig.get(f.caption).text.startsWith("Figure 4"),"its caption");
        check(f.area.r<=330,"left column only: "+f.area.r);
        check(TextBlocks.figure(fig,120,70)==null,"a tap on the paragraph above is text");
        check(TextBlocks.figure(fig,120,204)==null,"a tap on the caption is text");
        check(TextBlocks.figure(fig,400,140)==null,"the right column beside the figure is not it");
        TextBlocks.Figure t=TextBlocks.figure(fig,400,245);
        check(t!=null&&fig.get(t.caption).text.startsWith("Table 2")&&t.area.t>220&&t.area.b<300,"a table under its caption: "+(t==null?null:t.area.t+".."+t.area.b));
        // Between two paragraphs with no caption there is no figure.
        line("One paragraph of ordinary body text that is long enough to count here.",40,60);
        line("Its second line makes it a real paragraph of the page body text.",40,72);
        line("Its third line closes it and leaves a gap below for the next one.",40,84);
        line("Another paragraph of ordinary body text that is long enough to count.",40,130);
        line("Its second line makes it a real paragraph of the page body text too.",40,142);
        line("Its third line closes it, and nothing on this page is a caption.",40,154);
        check(TextBlocks.figure(TextBlocks.tappable(page()),120,110)==null,"no caption, no figure");
        System.out.println("PASS text blocks: two columns, hyphen join, caption, formula and link skipped, references, heading and caption for taps, tap hit-test, figures and tables by caption");
    }
}
