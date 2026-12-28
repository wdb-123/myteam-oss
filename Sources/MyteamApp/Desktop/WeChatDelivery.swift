import AppKit
import FreefallMac
import MyteamCore
import ScreenCaptureKit
import Vision

/// No WeChat plug-in, private API or chat database. Freefall posts to exactly
/// one PID. Only the visible WeChat window is captured, in memory.
@MainActor enum WeChatDelivery {
    private struct Word: Sendable {
        let text: String
        let point: CGPoint
        var normalized: String { FileAssistant.normalize(text) }
        var send: Bool { ["send","发送","傳送","發送"].contains(normalized) }
    }
    private struct Frame {
        let id: CGWindowID
        let rect: CGRect
        let words: [Word]
        var title: Word? {
            let matches = words.filter { $0.point.y < 44 && $0.point.x > 185 && FileAssistant.matches($0.text) }
            return matches.count == 1 ? matches[0] : nil
        }
        func message(_ name:String) -> Bool {
            words.contains { $0.point.y > 52 && $0.point.x > rect.width * 0.52 && $0.normalized == FileAssistant.normalize(name) }
        }
    }
    private static var attempted = [String:Date]()
    private static var busy = false
    private static func capture(_ window:SCWindow) async throws -> Frame {
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.width = Int(window.frame.width * 2)
        config.height = Int(window.frame.height * 2)
        let image = try await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(desktopIndependentWindow:window),configuration:config)
        let size = window.frame.size
        let words = try await Task.detached(priority:.userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US","zh-Hans","zh-Hant"]
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage:image,options:[:]).perform([request])
            return (request.results ?? []).compactMap { observation -> Word? in
                guard let best = observation.topCandidates(1).first, best.confidence >= 0.45 else { return nil }
                let b = observation.boundingBox
                return Word(text:best.string,point:CGPoint(x:b.midX * size.width,y:(1-b.midY)*size.height))
            }
        }.value
        return Frame(id:window.windowID,rect:window.frame,words:words)
    }
    private static func windows(_ app:NSRunningApplication) async throws -> [SCWindow] {
        let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
        return content.windows.filter { $0.owningApplication?.processID == app.processIdentifier &&
            $0.frame.width >= 200 && $0.frame.height >= 100 && $0.windowLayer >= 0 }
    }
    private static func click(_ point:CGPoint, in frame:Frame, app:NSRunningApplication) throws {
        let global = CGPoint(x:frame.rect.minX+point.x,y:frame.rect.minY+point.y)
        let pid = app.processIdentifier
        guard frame.rect.contains(global), app.isActive, FreefallDesktop.enabled,
              Apps.pidAt(global) == pid, CGEventPoster.windowID(pid:pid,at:global) == frame.id else {
            throw ClientError("微信窗口有遮挡或焦点变化，已停止。")
        }
        let poster = CGEventPoster()
        for kind in [OSEvent.Kind.mouseDown,.mouseUp] {
            try poster.post(OSEvent(kind,x:global.x,y:global.y),to:.process(pid))
        }
    }
    static func send(_ file:URL, live:@escaping @Sendable () -> Bool) async throws -> String {
        guard !busy, CGPreflightScreenCaptureAccess() else { throw ClientError("请检查屏幕读取权限或等待当前交付结束。") }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier:FreefallDesktop.wechat)
        guard apps.count == 1, let app = apps.first, app.bundleURL?.path == "/Applications/WeChat.app" else {
            throw ClientError("请打开 Mac 微信，登录后选择文件传输助手。")
        }
        func check() throws {
            guard live(), FreefallDesktop.enabled, app.isActive, !app.isTerminated else {
                throw ClientError("任务中止或微信失去焦点。请检查微信，不要重复投递。")
            }
        }
        let name = file.lastPathComponent
        attempted = attempted.filter { Date().timeIntervalSince($0.value) < 600 }
        guard attempted[file.path] == nil else { throw ClientError("该文件近期已交给微信，请查看发送状态，不重复提交。") }
        busy = true
        defer { busy = false }
        guard live(), app.activate(options:[]) else { throw ClientError("无法激活微信。") }
        try await Task.sleep(for:.milliseconds(450))
        try check()
        let open = try await windows(app)
        guard open.count == 1, let window = open.first, window.frame.width > 550, window.frame.height > 340 else {
            throw ClientError("请先登录微信，关闭提示框，只保留微信主窗口。")
        }
        var main = try await capture(window)
        try check()
        // Never type a search string or press Return in an unidentified chat.
        if main.title == nil {
            let matches = main.words.filter { $0.point.x < min(360,main.rect.width*0.4) && $0.point.y > 55 && FileAssistant.matches($0.text) }
            guard matches.count == 1 else { throw ClientError("未找到唯一的文件传输助手。请在微信打开该会话或置顶。") }
            try click(matches[0].point,in:main,app:app)
            try await Task.sleep(for:.milliseconds(450))
            main = try await capture(window)
        }
        guard let title = main.title else { throw ClientError("无法核验文件传输助手标题，未粘贴。") }
        guard !main.message(name) else { throw ClientError("当前聊天出现了同名文件，请先核对，未重复发送。") }
        let input = CGPoint(x:main.rect.width - 154,y:main.rect.height - 87)
        guard input.x > title.point.x, !main.words.contains(where:{ $0.point.x > title.point.x - 50 &&
            $0.point.y > main.rect.height - 105 && $0.point.y < main.rect.height - 48 }) else {
            throw ClientError("无法确认输入区为空，保留原草稿。")
        }
        try check()
        try click(input,in:main,app:app)
        try await Task.sleep(for:.milliseconds(180))
        let before = try await capture(window)
        guard before.title != nil, let focused = try await windows(app).first,
              focused.windowID == main.id, focused.frame == main.rect else { throw ClientError("微信会话发生变化，未粘贴。") }
        try check()
        let pb = NSPasteboard.general
        let saved = (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType:type).map { (type,$0) } }
        }
        pb.clearContents()
        let wrote = pb.writeObjects([file as NSURL])
        let stamp = pb.changeCount
        defer {
            if pb.changeCount == stamp {
                pb.clearContents()
                let items = saved.map { data in
                    let copy = NSPasteboardItem()
                    for (type,bytes) in data { copy.setData(bytes,forType:type) }
                    return copy
                }
                if !items.isEmpty { pb.writeObjects(items) }
            }
        }
        guard wrote, pb.changeCount == stamp else { throw ClientError("剪贴板忙，未粘贴。") }
        try check()
        attempted[file.path] = Date()
        try FreefallDesktop.post("v",command:true,to:app)
        try await Task.sleep(for:.milliseconds(700))
        let frames = try await windows(app)
        guard let current = frames.first(where:{ $0.windowID == main.id }), current.frame == main.rect,
              frames.count <= 2 else { throw ClientError("微信窗口有变化，请核对附件，勿重发。") }
        let chat = try await capture(current)
        let dialog = frames.first { $0.windowID != main.id }
        let preview:Frame
        if let dialog { preview = try await capture(dialog) } else { preview = chat }
        let buttons = preview.words.filter { $0.send && $0.point.y > preview.rect.height * 0.45 &&
            (dialog != nil || $0.point.x > title.point.x) }
        let labels = preview.words.filter { dialog != nil || ($0.point.x > title.point.x - 60 && $0.point.y > 50) }
        let recipient = chat.title != nil && (dialog == nil || labels.contains { FileAssistant.matches($0.text) })
        guard FileAssistant.permitsSend(file:name,preview:labels.map(\.text),assistant:recipient,sendCount:buttons.count),
              let button = buttons.first else {
            throw ClientError("微信未确认唯一的助手、文件名和发送按钮。请检查预览，未点击发送，勿重试。")
        }
        try check()
        try click(button.point,in:preview,app:app)
        for delay in [650,1200,1800] {
            try await Task.sleep(for:.milliseconds(delay))
            try check()
            let final = try await windows(app)
            guard final.count == 1, let visible = final.first, visible.windowID == main.id else { continue }
            let receipt = try await capture(visible)
            if receipt.title != nil, receipt.message(name),
               !receipt.words.contains(where:{ $0.normalized == "发送失败" || $0.normalized == "failed" }) {
                return "微信文件传输助手会话已显示「\(name)」文件卡片。未核实手机端下载。"
            }
        }
        throw ClientError("已点击一次发送，尚未核实回执，请在文件传输助手核对，勿重发。")
    }
}
