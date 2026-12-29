// Exercise the offline transcript in the system WebKit at phone width.
import AppKit
import WebKit

@MainActor final class RenderTest: NSObject, WKNavigationDelegate {
    var web: WKWebView!
    func start() throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        for path in ["website/remote-math.js", "website/remote-markdown.js", "iPhone/MyteamPhone/Transcript.js"] {
            let script = try String(contentsOfFile: path, encoding: .utf8)
            config.userContentController.addUserScript(.init(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 390, height: 850), configuration: config)
        web.navigationDelegate = self
        if CommandLine.arguments.contains("--light") { web.appearance = NSAppearance(named: .aqua) }
        web.loadHTMLString(try String(contentsOfFile: "iPhone/MyteamPhone/Transcript.html", encoding: .utf8), baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let message = #"""
        ## 实验结果
        一共完成 **36 次测试**。调整后，误差从 \(14.8\) mm 降到了 \(6.2\) mm。
        | 方案 | 平均误差 | 成功率 |
        | :--- | ---: | ---: |
        | 原始策略 | 14.8 mm | 77.8% |
        | 调整后 | 6.2 mm | **94.4%** |

        ### 误差怎么算？
        采用均方根误差，$n$ 表示样本数。
        \[
        \mathrm{RMSE}=\sqrt{\frac{1}{n}\sum_{i=1}^{n}(x_i-\hat{x}_i)^2}
        \]

        - 使用相同的样本与随机种子。
        - 详细记录见 [项目文档](https://myteam.sale)。

        """# + "\n" + String(repeating: "~", count: 3) + "\nlet distance = hypot(dx, dy)\n~~~"
        let payload: [String:Any] = ["items":[["id":"1","x":"帮我整理这次的实验数据","r":"u",
                                               "media":[["k":"image","name":"photo-1.jpg"],["k":"image","name":"photo-2.jpg"]]],
            ["id":"2","x":message,"r":"m","who":"算法研究 · 阿研","media":[["k":"video","name":"轨迹回放.mp4"]]]],"recipient":"r","more":false]
        web.callAsyncJavaScript("""
            window.updateChat(data);
            const count = s => document.querySelectorAll(s).length;
            const width = document.documentElement.scrollWidth;
            if (getComputedStyle(document.documentElement).backgroundColor !== 'rgb(254, 249, 238)') throw new Error('unexpected theme');
            if (count('.gallery .tile')!==3 || count('.gallery.single')!==1 || !count('.tile.video .state')) throw new Error('media tiles');
            window.showMedia('1:0', 'data:image/jpeg;base64,/9j/4AAQ');
            window.showMedia('1:1', 'javascript:alert(1)');
            if (count('.tile.ready')!==1) throw new Error('only safe pictures show');
            if (count('table tr')!==3 || count('math')!==4 || !count('msqrt') || !count('mfrac') || !count('pre code') || count('ul li')!==2 || width>390) {
               throw new Error([width, count('table tr'), count('math'),count('mfrac'), count('msqrt'), count('ul li')].join(','));
            }
            window.scrollTo(0,0);
            return document.querySelector('main').offsetHeight;
            """, arguments:["data":payload], in:nil, in:.page) { result in
            switch result {
            case .failure(let e): print(e as NSError); exit(1)
            case .success(let height): print("height",height)
            }
            webView.takeSnapshot(with:nil) { image, error in
                guard let image, let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                      let data = bitmap.representation(using: .png, properties: [:]) else { exit(2) }
                try! data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
                self.testWide()
            }
        }
    }

    func testWide() {
        web.callAsyncJavaScript(#"""
            const row = '| A | B | C | D | E | F |\n|---|---|---|---|---|---|\n|' + '123.45 mm|'.repeat(6);
            const long = '$$' + 'x_1+'.repeat(30) + 'x_n$$';
            const text = row + '\n\n' + long + '\n\n<script>throw 1</script><img src="https://example.org">';
            window.updateChat({items:[{id:'3',x:text,r:'m'}]});
            if (document.querySelector('script,img') || document.documentElement.scrollWidth>390) throw new Error('escaped content or document overflow');
            for(const node of document.querySelectorAll('.table,.math-block')) {
                if (node.scrollWidth<=node.clientWidth) throw new Error(node.className+' did not scroll');
            }
            const checked = document.querySelectorAll('.table,.math-block').length;
            const rows = Array.from({length:25}, (_,i) => ({id:'r'+i, x:'测试对话 '+i, r:'m'}));
            window.updateChat({recipient:'test', items:rows});
            window.scrollTo(0,140);
            const pos = document.querySelector('article').getBoundingClientRect().top;
            window.updateChat({recipient:'test', items:[{id:'older', x:'更早的消息',r:'m'},...rows]});
            if (Math.abs(pos - document.querySelectorAll('article')[1].getBoundingClientRect().top)>1) throw new Error('scroll jump');
            const report = {id:'report',r:'m',m:'owner',document:'run-test',x:'报告'};
            window.setPortraits({owner:'data:image/png;base64,AAAA', bad:'javascript:1'});
            window.updateChat({recipient:'group', items:[report]});
            if (!document.querySelector('.author img') || !document.querySelector('.open-document')) throw new Error('missing portrait or report');
            // A message that came while the conversation was off screen sits under the new-messages divider.
            const old = {id:'u1',r:'m',x:'早先的回复'};
            window.updateChat({recipient:'unread', items:[old], active:true});
            if (document.querySelector('.unread')) throw new Error('divider without new messages');
            window.updateChat({recipient:'unread', items:[old, {id:'u2',r:'m',x:'离开时的新回复'}], active:false});
            if (document.querySelector('.unread')?.nextElementSibling?.textContent.indexOf('离开时的新回复') < 0) throw new Error('missing divider');
            window.updateChat({recipient:'unread', items:[old, {id:'u2',r:'m',x:'离开时的新回复'}], active:true, pending:['好的']});
            if (document.querySelector('.unread')) throw new Error('divider stays after the owner answers');
            // A reply being written shows below the transcript and goes when it is done.
            window.updateDrafts([{id:'t1', m:'owner', who:'员工', x:'正在写 **第一段**'}]);
            if (!document.querySelector('#live .draft strong') || !document.querySelector('#live .typing')) throw new Error('missing draft');
            window.updateDrafts([{id:'t1', m:'owner', who:'员工', x:'正在写 **第一段**，第二段'}]);
            if (document.querySelectorAll('#live .draft').length !== 1) throw new Error('draft repeated');
            window.updateDrafts([]);
            if (document.querySelector('#live .draft')) throw new Error('draft left behind');
            window.updateChat({recipient:'reader',items:[{id:'book',r:'report',x:'全文\\n\\n'.repeat(80)}]});
            if (window.scrollY > 1 || document.querySelector('.author,.open-document')) throw new Error('report should open at top');
            return checked;
            """#,arguments:[:],in:nil,in:.page) { result in
            guard case .success(let count) = result, count as? Int == 2 else { print(result); exit(1) }
            print("PASS: 390pt transcript, table, formula, code, list, HTML isolation, wide scrolling")
            self.testFlow()
        }
    }

    func testFlow() {
        let message = """
        ### 二、三者的关系

        ```text
        筹资（找钱） → 投资（买能力） → 经营（赚钱）
             ↑                                  │
             └──── 赚到的钱还债、分红、再投资 ←──┘
        ```

        一句话：**拿钱、花钱买能力、用能力赚钱，再循环。**

        ### 三、三张表的关系

        ```text
        利润表：本月利润
              │ 利润计入"所有者权益"
              ▼
        资产负债表：资产 = 负债 + 权益
              ▲
              │ 期末现金 = 资产负债表上的"货币资金"
        现金流量表：本月现金增减
        ```
        """
        web.callAsyncJavaScript(#"""
            const show = (x,r) => window.updateChat({recipient:'diagrams',items:[{id:'d',r,x}]});
            const count = s => document.querySelectorAll(s).length;
            const fence = (text, lang = 'text') => '~~~'+lang+'\n'+text+'\n~~~';
            for (const text of [fence('A\n↓\nB','python'),fence('A\n│\nB'),fence('A\n↓'),
                                fence('A → B\n↑   │\n└───'), '~~~text\nA\n↓\nB']) {
                show(text, 'm');
                if (count('.flow') || !count('pre code')) throw new Error('code fallback');
            }
            show(fence('A <img src=x>\n↓\nB'), 'm');
            if (count('img') || count('.flow-card') !== 2) throw new Error('unsafe diagram');
            show(sample, 'report');
            if (count('.flow')!==2 || count('.flow-card')!==6 || count('.flow-return')!==1 ||
                count('.flow-edge.reverse')!==1 || document.querySelector('.focus strong').textContent!=='资产负债表' ||
                document.querySelector('.flow-return').textContent!=='赚到的钱还债、分红、再投资') throw new Error('wrong diagram');
            if (getComputedStyle(document.querySelector('#copy-menu')).display!=='none') throw new Error('copy menu');
            const captured = [];
            window.webkit = {messageHandlers:{copyText:{postMessage:t=>captured.push(t)}}};
            document.querySelector('.flow button').click();
            window.copyConversation();
            if (!captured[0]?.includes('└────') || !captured[1]?.includes('      ▲') || captured[1].includes('复制原文'))
                throw new Error('lost source '+captured);
            document.querySelector('#copy-toast').hidden = true;
            if (document.documentElement.scrollWidth>390 || [...document.querySelectorAll('.flow-card strong,.flow-card span,.flow-return')].some(n=>n.scrollWidth>n.clientWidth+1)) throw new Error('overflow '+document.documentElement.scrollWidth);
            window.scrollTo(0,0);
            return true;
            """#, arguments:["sample":message], in:nil, in:.page) { result in
            guard case .success = result else { print(result); exit(1) }
            self.web.takeSnapshot(with:nil) { image, _ in
                guard let image, let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data:tiff),
                      let data = bitmap.representation(using:.png,properties:[:]) else { exit(2) }
                try! data.write(to: URL(fileURLWithPath:CommandLine.arguments[1]).deletingLastPathComponent().appendingPathComponent("relations.png"))
                print("PASS: convergence, cycle, original copy, escaping, code fallback and width")
                exit(0)
            }
        }
    }
}

let app = NSApplication.shared
let test = RenderTest()
try test.start()
DispatchQueue.main.asyncAfter(deadline: .now()+20) { exit(3) }
app.run()
