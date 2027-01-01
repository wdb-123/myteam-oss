package sale.myteam.android;

public final class PageCropTest {
    private static boolean[] page(int n,int[]... spans){
        boolean[] ink=new boolean[n];
        for(int[] s:spans)for(int x=s[0];x<=s[1];x++)ink[x]=true;
        return ink;
    }
    private static void expect(int[] got,int lo,int hi,String what){
        if(got==null||got[0]!=lo||got[1]!=hi)
            throw new AssertionError(what+": "+(got==null?"null":got[0]+".."+got[1])+" != "+lo+".."+hi);
    }
    public static void main(String[] args){
        // arXiv page 1 at 320 px: the vertical stamp sits at 3–6 % of the width, the text from 11 %.
        expect(PageCrop.body(page(320,new int[]{9,20},new int[]{36,290})),36,290,"arXiv side stamp");
        // A wide-text template (R3M-WAM) leaves only 7 px between the stamp and the text.
        expect(PageCrop.body(page(320,new int[]{12,21},new int[]{28,291})),28,291,"stamp close to wide text");
        // Two columns with a gutter wider than the join distance stay one body.
        expect(PageCrop.body(page(320,new int[]{30,150},new int[]{165,290})),30,290,"two columns");
        // Review copies number lines on both sides.
        expect(PageCrop.body(page(320,new int[]{6,12},new int[]{40,280},new int[]{305,312})),40,280,"line numbers");
        // A wide figure that reaches the edge is content, not a stamp.
        expect(PageCrop.body(page(320,new int[]{0,60},new int[]{70,290})),0,290,"edge figure");
        // A narrow strip far from the edge (a centred equation) is kept.
        expect(PageCrop.body(page(320,new int[]{40,52},new int[]{70,290})),40,290,"inner strip");
        // A page with only a narrow mark keeps it rather than returning nothing.
        expect(PageCrop.body(page(320,new int[]{8,14})),8,14,"only a mark");
        if(PageCrop.body(new boolean[320])!=null)throw new AssertionError("blank page");
        System.out.println("PASS page crop: arXiv stamp, two columns, line numbers, edge figure, inner strip, blank");
    }
}
