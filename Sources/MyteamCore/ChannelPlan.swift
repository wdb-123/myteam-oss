import Foundation

public extension Outlet {
    static let studioChannels: [Outlet] = [.rednote, .officialAccount, .wechat]
    var sauName: String? {
        switch self {
        case .rednote: "xiaohongshu"
        case .wechat: "tencent"
        default: nil
        }
    }
}

/// A channel-specific copy. A planned date is editorial metadata, never a grant to publish.
public struct ChannelPlan: Codable, Equatable, Identifiable, Sendable {
    public enum Route: String, Codable, CaseIterable, Sendable {
        case web = "创作中心", local = "Social Auto Upload", cloud = "AiToEarn", official = "微信官方接口"
    }
    public let id: UUID
    public var outlet: Outlet
    public var route: Route = .web
    public var international = false
    public var account = ""
    public var coverID: String?
    public var title: String
    public var body: String
    public var planned: Date?
    public var filmID: UUID?
    public package(set) var receiptID: UUID?

    public init(_ outlet: Outlet, campaign: Campaign) {
        id = UUID()
        self.outlet = outlet
        if outlet == .officialAccount { route = .official }
        title = campaign.title
        body = campaign.caption
        filmID = campaign.selectedFilm
    }

    public var copy: String { [title,body].filter { !$0.isEmpty }.joined(separator:"\n") }
    public var action: String {
        switch (route,outlet) {
        case (.local,.wechat): "上传到视频号草稿箱"
        case (.official,.officialAccount): "保存至公众号草稿箱"
        case (.local,.officialAccount): "请改用官方接口"
        case (.local,.rednote): "复制并打开小红书"
        case (.cloud,_): "复制并打开 AiToEarn"
        default: "复制并打开创作中心"
        }
    }
    public var notice: String {
        switch (route,outlet) {
        case (.local,.wechat): "会向视频号上传成片和文案并尝试保存草稿。请在平台核对后自行发表。"
        case (.official,.officialAccount): "通过微信官方接口发送标题、正文及永久封面素材 ID，仅保存草稿。请在公众号后台检查并自行发表。"
        case (.local,.rednote): "使用所选本机会话打开创作中心。文案复制到剪贴板，素材和发布由你操作。"
        default: "文案复制到剪贴板。请在浏览器内核对实际登录账号，自行选素材并发布。"
        }
    }
    public static func validAlias(_ value: String) -> Bool {
        (1...32).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || $0 == 45
        } && !value.hasPrefix("-")
    }
    public func validate() throws {
        guard Outlet.studioChannels.contains(outlet), !title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
            throw ClientError("请选择支持的渠道并填写标题。")
        }
        if route == .official {
            guard outlet == .officialAccount, Self.validAlias(account) else { throw ClientError("请选择通过官方接口连接的公众号。") }
            guard let coverID, !coverID.isEmpty, coverID.utf8.count <= 256,
                  coverID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_=".contains($0)) }) else {
                throw ClientError("请填写本公众号的永久封面素材 ID。")
            }
        }
        if route == .local && outlet.sauName == nil { throw ClientError("已停用公众号模拟登录，请编辑计划并选择微信官方接口。") }
        if route == .local && !Self.validAlias(account) { throw ClientError("请先选择本机扫码账号。") }
        if outlet == .officialAccount && body.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { throw ClientError("请输入公众号正文。") }
        if outlet == .wechat && filmID == nil { throw ClientError("请在多平台发布页先选一份 MP4 成片。") }
    }
}
