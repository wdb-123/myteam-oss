package sale.myteam.android;

import java.util.*;
import java.util.regex.*;

/** Preserve exact source identifiers even when the model localizes a name. */
final class PaperTerms {
    private static final Pattern TERM=Pattern.compile("(?<![A-Za-z0-9])(?:R[³3]M[-‐‑]WAM|[A-Z][a-zA-Z0-9]*Bench(?:[-_][A-Za-z0-9]+)?|LaWAM|WAM|VLA|LIBERO|OpenVLA|RLBench|CALVIN|[A-Z]{2,}[a-z]+[A-Z][a-zA-Z0-9]*)(?![A-Za-z0-9])");
    static String clean(String s){
        return s.replace("di!usion","diffusion").replace("e!ective","effective")
            .replace("e\"cient","efficient").replace("di!er","differ")
            .replaceAll("(?i)\\b(exam) (ining|ines|ined)\\b","$1$2")
            .replaceAll("(?i)\\b(implemen) (tation|ting|ted)\\b","$1$2")
            .replaceAll("(?i)\\b(su) (pervision|pervised)\\b","$1$2")
            .replaceAll("(?i)\\b(re) (taining|tain|tained)\\b","$1$2");
    }
    private static final Pattern URL=Pattern.compile("(?i)(https?://|www\\.|\\S+@\\S+\\.\\w|doi:|arxiv:\\d|github\\.com)");
    /** Navigation rows, links and symbol strings. A translation can only garble them. */
    static boolean literal(String s){
        String text=s.trim();
        if(text.isEmpty()||URL.matcher(text).find())return true;
        String[] parts=text.split("\\s*[|·•§¶]\\s*");
        if(parts.length>=3){
            int shortParts=0;
            for(String part:parts)if(part.split("\\s+").length<=3)shortParts++;
            if(shortParts*4>=parts.length*3)return true;
        }
        int letters=0;
        for(int i=0;i<text.length();i++)if(Character.isLetter(text.charAt(i)))letters++;
        return letters*2<text.length();
    }
    /** Drop punctuation a small model invents at the edges, and symbols the source never had. */
    static String tidy(String source,String answer){
        if(literal(source))return "";
        String out=answer.trim().replaceAll("^[。，、；：」』）】\\s]+","").replaceAll("[「『（【\\s]+$","");
        for(String mark:new String[]{"§","¶","|"})if(!source.contains(mark))out=out.replace(mark,"");
        return out.trim();
    }
    static Set<String> names(String s){
        Set<String> out=new LinkedHashSet<>();Matcher m=TERM.matcher(s);
        while(m.find())out.add(m.group());
        return out;
    }
    static String prompt(String s){
        String text=clean(s);
        StringBuilder rule=new StringBuilder();
        if(text.matches("(?is).*\\b(robotics?|manipulation|observations?|policy|policies|actions?|VLA|memory|denoising)\\b.*"))
            rule.append("observation = 观测\naction = 动作\npolicy = 策略\nmemory = 记忆\nlatent action = 潜在动作\ndenoising = 去噪\ninherited = 沿用的\n");
        for(String term:names(text))rule.append(term).append(" = ").append(term).append('\n');
        return (rule.length()==0?"":"参考下面的翻译：\n"+rule+"\n")+"将以下学术论文文本翻译为中文，只输出译文，保留公式和数字：\n\n"+text;
    }
    static String plain(String source){
        return "将以下文本翻译为中文，注意只需要输出翻译后的结果，不要额外解释：\n\n"+clean(source);
    }
    private static final Pattern GLOSSARY=Pattern.compile(
        "^(?:[\\p{L}\\p{N}_ -]{1,48}\\h*=\\h*[\\p{L}\\p{N}_ -]{1,48}\\h*(?:\\R|$)){2,}");
    static String restore(String source,String answer){
        // Some small models echo the examples instead of translating the input.
        if(!source.contains("="))answer=GLOSSARY.matcher(answer).replaceFirst("").trim();
        if(answer.isEmpty())return "";
        if(source.contains("RMBench"))answer=answer.replaceAll("人民币(?:机器人|基准(?:测试)?|长凳)?","RMBench")
            .replaceAll("(?i)RM[ -]?Bench","RMBench");
        if(source.contains("one or three"))answer=answer.replace("一三次","一次或三次").replace("一或三次","一次或三次");
        if(source.toLowerCase(Locale.ROOT).contains("memory")&&source.matches("(?is).*(RMBench|robot|manipulation|polic|denoising|WAM).*"))
            answer=answer.replace("内存","记忆");
        if(source.contains("memory module")&&source.contains("GRU"))
            answer=answer.replace("内存模块","记忆模块").replace("作者使用","写入器使用");
        if(source.contains("inherited action"))answer=answer.replace("遗传动作","沿用的动作");
        for(String term:names(source)){
            if(!answer.contains(term)){
                String variant=term.replace("³","3").replace('‑','-').replace('‐','-');
                answer=answer.replaceAll("(?i)(?<![a-z0-9])"+Pattern.quote(variant)+"(?![a-z0-9])",Matcher.quoteReplacement(term));
            }
            // Never fabricate a missing reference at the end of a translated sentence.
            if(!answer.contains(term))return "";
        }
        return answer;
    }
}
