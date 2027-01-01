package sale.myteam.android;

import java.util.ArrayList;
import java.util.List;

/**
 * The horizontal extent of a page's body text, from which columns have ink.
 * A narrow strip at the page edge, apart from the text, is a stamp such as arXiv's
 * vertical "arXiv:2612.40608v1 [cs.RO]" line or review line numbers: it is left out,
 * so the text is centred and not pushed aside.
 */
final class PageCrop {
    private PageCrop(){}

    /** First and last inked column of the body, or null for a blank page. */
    static int[] body(boolean[] ink){
        int n=ink.length;
        int join=Math.max(2,Math.round(n*.01f));
        List<int[]> runs=new ArrayList<>();
        for(int x=0;x<n;x++){
            if(!ink[x])continue;
            int[] last=runs.isEmpty()?null:runs.get(runs.size()-1);
            if(last!=null&&x-last[1]<=join)last[1]=x;
            else runs.add(new int[]{x,x});
        }
        if(runs.isEmpty())return null;
        float narrow=n*.06f, edge=n*.15f;
        while(runs.size()>1){
            int[] s=runs.get(0);
            if(s[1]-s[0]+1<narrow&&s[1]<edge)runs.remove(0);else break;
        }
        while(runs.size()>1){
            int[] s=runs.get(runs.size()-1);
            if(s[1]-s[0]+1<narrow&&s[0]>n-edge)runs.remove(runs.size()-1);else break;
        }
        return new int[]{runs.get(0)[0],runs.get(runs.size()-1)[1]};
    }
}
