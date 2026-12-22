import Foundation

extension Assignment {
    /// A greeting or thank-you with nothing to do in the project.
    ///
    /// Such a message runs read-only even for a member who may write, so greeting
    /// several members at once never makes them queue for the project write lock.
    /// Anything beyond pleasantries keeps the member's normal access.
    public var isSmallTalk: Bool {
        guard (attachments ?? []).isEmpty, (references ?? []).isEmpty, context == nil, branch == nil, transfers == nil else { return false }
        return Self.isPleasantry(instruction)
    }

    static let pleasantries = [
        "大家好", "你们好", "你好", "您好", "早上好", "中午好", "下午好", "晚上好", "早安", "午安", "晚安",
        "哈喽", "嗨", "在吗", "在不在", "谢谢", "多谢", "感谢", "辛苦了", "辛苦", "收到", "好的", "各位", "早",
        "hello", "hi", "hey", "thanks", "thankyou", "thx", "ok", "okay",
    ].sorted { $0.count > $1.count }

    package static func isPleasantry(_ text: String) -> Bool {
        var rest = text.lowercased().replacingOccurrences(of: "@[^\\s@]+", with: "", options: .regularExpression)
        rest.unicodeScalars.removeAll {
            CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.punctuationCharacters.contains($0) ||
                CharacterSet.symbols.contains($0) || $0.properties.isEmojiPresentation
        }
        guard !rest.isEmpty, rest.count <= 12 else { return false }
        for phrase in pleasantries { rest = rest.replacingOccurrences(of: phrase, with: "") }
        rest.removeAll { "啊呀哈呢嘛哦喔啦了们~".contains($0) }
        return rest.isEmpty
    }
}
