package sale.myteam.android;

public class PaperTermsTest {
    private static void equal(String expected,String value){
        if(!expected.equals(value))throw new AssertionError("Expected "+expected+", received "+value);
    }
    public static void main(String[] args){
        equal("在RMBench和真实机器人上",PaperTerms.restore("on RMBench and real robots","在人民币机器人和真实机器人上"));
        equal("人民币",PaperTerms.restore("Chinese yuan","人民币"));
        equal("一次或三次",PaperTerms.restore("one or three additions","一三次"));
        equal("R³M-WAM 的记忆",PaperTerms.restore("R³M-WAM memory","R3M-WAM 的内存"));
        equal("计算机内存",PaperTerms.restore("computer memory","计算机内存"));
        equal("",PaperTerms.restore("We evaluated on LIBERO","我们进行了评估"));
        equal("efficient diffusion examining supervision",PaperTerms.clean("e\"cient di!usion exam ining su pervision"));
        if(!PaperTerms.prompt("robot policy on RMBench").contains("RMBench = RMBench"))throw new AssertionError();
        equal("",PaperTerms.restore("a policy","观测 = 观测\n动作 = 动作\n策略 = 策略"));
        equal("我们提出了R3M-WAM",PaperTerms.restore("R3M-WAM","动作 = 动作  \nR3M-WAM = R3M-WAM  \n\n我们提出了R3M-WAM"));
        equal("记忆模块",PaperTerms.restore("GRU memory module","内存模块"));
        // Navigation rows, links and symbols keep the original; a model only garbles them.
        if(!PaperTerms.literal("Home Page | Harness | Model"))throw new AssertionError("nav row");
        if(!PaperTerms.literal("Code: https://github.com/example/r3m-wam"))throw new AssertionError("url");
        if(!PaperTerms.literal("∇θ L(θ) = Σ ‖x − y‖² · 0.5"))throw new AssertionError("symbols");
        if(PaperTerms.literal("We evaluate the policy on real robots | and report the success rate over all trials."))throw new AssertionError("sentence");
        equal("",PaperTerms.tidy("Home Page | Harness | Model","。」主页 | § 套件 | § 模型」"));
        equal("我们评估了策略。",PaperTerms.tidy("We evaluated the policy.","。」我们评估了§策略。"));
        System.out.println("PASS: names, dropped term, currency, observation context, OCR breaks, links and symbols kept");
    }
}
