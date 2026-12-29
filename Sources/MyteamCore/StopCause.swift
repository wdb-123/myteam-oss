import Foundation

/// Why a run ended without a result, kept as a short code next to the run and the daily task.
/// The owner sees `what` and `advice`; the original message stays in the chat.
public enum StopCause: String, Codable, Sendable, CaseIterable {
    /// The owner pressed stop.
    case owner
    /// Handed to someone else, or the task it belonged to was stopped.
    case replaced
    /// Myteam quit, restarted or switched teams while it ran.
    case interrupted
    /// The tool went quiet, took too long or was busy.
    case unresponsive
    case network
    case signedOut
    case quota
    /// Something only the owner can set up: a member, a project, a permission, Cage's network.
    case setup
    case noReply
    case failed

    /// Worth one more try by itself a few minutes later.
    public var transient: Bool {
        switch self {
        case .interrupted, .unresponsive, .network, .noReply, .failed: true
        case .owner, .replaced, .signedOut, .quota, .setup: false
        }
    }

    public var what: String {
        switch self {
        case .owner: "你停止了这次任务"
        case .replaced: "任务改派给了别人，或所属的任务已停止"
        case .interrupted: "Myteam 退出或重启，任务中断了"
        case .unresponsive: "AI 工具长时间没有回应"
        case .network: "网络连不上"
        case .signedOut: "AI 工具的登录失效了"
        case .quota: "AI 工具额度用完了"
        case .setup: "设置不完整，任务没能执行"
        case .noReply: "做完了，但没有返回正文"
        case .failed: "AI 工具执行出错"
        }
    }

    public var advice: String {
        switch self {
        case .owner: "需要时可以点「重试」再做一次。"
        case .replaced: "不需要处理。"
        case .interrupted: "保持 Myteam 打开，或点「重试」。"
        case .unresponsive: "在「AI 状态」看看工具是否正常，再点下方「重试」。"
        case .network: "检查网络或代理后点「重试」。"
        case .signedOut: "在终端或「AI 状态」重新登录这个工具，再点「重试」。"
        case .quota: "等额度恢复，或在员工「编辑」里设置备用引擎。"
        case .setup: "按原文提示补好设置后点「重试」。"
        case .noReply: "点「重试」再做一次。"
        case .failed: "看一下原文，再点下方「重试」。"
        }
    }

    /// A cancelled run: stopped with a note by a person, by the member card, or by quitting.
    public static func cancelled(note: String?, byOwner: Bool) -> StopCause {
        if byOwner { return .owner }
        guard let note else { return .interrupted }
        return note.isEmpty ? .owner : .replaced
    }

    /// Reads a failure message. Silence is checked before sign-in, because the stall message
    /// also tells the owner to check the sign-in.
    public static func classify(_ message: String) -> StopCause {
        let text = message.lowercased()
        func any(_ words: [String]) -> Bool { words.contains { text.contains($0.lowercased()) } }
        if any(["中途停下", "上次退出时", "未收到结果"]) { return .interrupted }
        if any(["额度", "quota", "usage limit", "rate limit"]) { return .quota }
        if any(["没有回应", "未返回首条事件", "没有新进度", "超时", "超过本次执行时限", "at capacity", "timed out", "reconnecting"]) { return .unresponsive }
        if text.contains("cage"), any(["配置网络", "出口检查"]) { return .setup }
        if any(["登录态不可用", "未登录", "重新登录", "登录失效", "not logged in", "unauthorized", "401"]) { return .signedOut }
        if any(["连不上网络", "网络不可用", "网络错误", "无法连接", "network", "econn", "enotfound"]) { return .network }
        if any(["不在团队", "缓存区", "绑定项目", "没有派出", "选择项目", "授权", "重新选择", "重新关联"]) { return .setup }
        if text.contains("没有返回正文") { return .noReply }
        return .failed
    }
}

public extension RunRecord {
    /// One line for the owner, empty for a finished run.
    var stopSummary: String? { reason.map { "\($0.what)。\($0.advice)" } }
}
