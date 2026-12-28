import Foundation
import NaturalLanguage

/// Words and keywords as routing compares them.
extension SecretaryRouter {
    final class Words { let set: Set<String>; init(_ set: Set<String>) { self.set = set } }
    /// Jobs, the last reply and its question are the same for every key the user types. NSCache is thread-safe.
    nonisolated(unsafe) static let known: NSCache<NSString, Words> = { let cache = NSCache<NSString, Words>(); cache.countLimit = 300; return cache }()

    static func terms(_ text: String) -> Set<String> {
        if let found = known.object(forKey: text as NSString) { return found.set }
        let set = split(text)
        known.setObject(Words(set), forKey: text as NSString)
        return set
    }

    static func split(_ text: String) -> Set<String> {
        let ignored: Set<String> = ["负责","工作","项目","任务","需要","分析","处理","帮助","查看","看看","一下","内容",
                                    "帮我","这个","那个","这里","那里","应该","为什么","怎么","还是","可以","能不能","一下子",
                                    "之前","刚才","继续","一个","现在","还有","完成","情况","做过","解决","什么","知道","你的","你们","是否","一下啊",
                                    "当前","问题","进行","相关","服务","系统","支持","检查","管理","那个","这个","the","and","for","with"]
        var result = Set<String>()
        let lower = text.lowercased()
        let tokenizer = NLTokenizer(unit:.word)
        tokenizer.setLanguage(.simplifiedChinese)
        tokenizer.string = lower
        for range in tokenizer.tokens(for:lower.startIndex..<lower.endIndex) {
            let word = String(lower[range])
            if (2...40).contains(word.count), !ignored.contains(word),
               word.contains(where:\.isLetter) { result.insert(word) }
        }
        // Keep short topic names stable even when adjacent words change segmentation.
        for label in ["截图","附件","表格","语音","群聊","头像","岗位","简历","报表","看板","宣传","宣发","海报","数据库"] where lower.contains(label) {
            result.insert(label)
        }
        return result
    }

    /// ASCII keywords match whole words only; Chinese keywords match anywhere.
    func contains(_ text: String, keyword: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: keyword)
        let pattern = keyword.unicodeScalars.allSatisfy(\.isASCII) ? "(?<![a-zA-Z0-9_])\(escaped)(?![a-zA-Z0-9_])" : escaped
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
