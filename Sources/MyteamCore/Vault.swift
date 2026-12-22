import CryptoKit
import Foundation

/// A password, key file, access token or proxy link. Only where it belongs is readable; the value itself is sealed separately.
public struct Credential: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case password = "密码", key = "钥匙文件", token = "接口密钥", link = "代理链接" }
    public enum State: String, Codable, Sendable { case found = "待确认", kept = "在用", old = "已停用", ignored = "不是密码" }
    public struct Source: Codable, Equatable, Sendable {
        /// The conversation it was read in, or nil for a file or manual entry.
        public let talk: String?
        public let title: String
        public let date: Date?
        public init(talk: String?, title: String, date: Date?) { (self.talk, self.title, self.date) = (talk, title, date) }
    }
    public let id: UUID
    public var kind: Kind
    public var state: State
    /// Without port. Empty when the text did not say which machine was meant.
    public var host: String
    public var port: String
    public var user: String
    public var note: String
    public var sources: [Source]
    /// Same value, same mark. Made with the vault's key, so it cannot be used to try out passwords.
    public let mark: String
    /// Where it was found, so that a later search does not bring back what the user has corrected.
    public let origin: String
    public var seen: Date? { sources.compactMap(\.date).max() }
    public var place: String { host + (port.isEmpty || port == "22" ? "" : ":" + port) }
}

public struct Finding: Equatable, Sendable {
    public let kind: Credential.Kind
    public let value: String
    public var host, port, user: String
    public var source: Credential.Source
    public init(_ kind: Credential.Kind, _ value: String, host: String = "", port: String = "", user: String = "", source: Credential.Source) {
        (self.kind, self.value, self.host, self.port, self.user, self.source) = (kind, value, host, port, user, source)
    }
}

/// One random key seals every value. It lives in the Mac's keychain; the recovery code is the same key written out.
public struct VaultKey: Sendable {
    let key: SymmetricKey
    public init() { key = SymmetricKey(size: .bits256) }
    public init(data: Data) throws {
        guard data.count == 32 else { throw ClientError("恢复码不完整。") }
        key = SymmetricKey(data: data)
    }
    public var data: Data { key.withUnsafeBytes { Data($0) } }

    private static let letters = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    /// Without I, L, O and U, which are easily misread.
    public var code: String {
        var bits = 0, value = 0, text: [Character] = []
        for byte in data {
            value = value << 8 | Int(byte); bits += 8
            while bits >= 5 { bits -= 5; text.append(Self.letters[value >> bits & 31]) }
            value &= (1 << bits) - 1
        }
        if bits > 0 { text.append(Self.letters[value << (5 - bits) & 31]) }
        return stride(from: 0, to: text.count, by: 4).map { String(text[$0..<min($0 + 4, text.count)]) }.joined(separator: "-")
    }
    public init(code: String) throws {
        var bits = 0, value = 0, bytes = Data()
        for letter in code.uppercased() where !letter.isWhitespace && letter != "-" {
            let letter: Character = letter == "O" ? "0" : letter == "I" || letter == "L" ? "1" : letter
            guard let n = Self.letters.firstIndex(of: letter) else { throw ClientError("恢复码里有不认识的字符。") }
            value = value << 5 | n; bits += 5
            if bits >= 8 { bits -= 8; bytes.append(UInt8(value >> bits & 255)); value &= (1 << bits) - 1 }
        }
        try self.init(data: bytes)
    }

    func seal(_ text: String, for id: UUID) throws -> String {
        guard let box = try AES.GCM.seal(Data(text.utf8), using: key, authenticating: Data(id.uuidString.utf8)).combined else { throw ClientError("加密失败。") }
        return box.base64EncodedString()
    }
    func open(_ sealed: String, for id: UUID) throws -> String {
        guard let data = Data(base64Encoded: sealed), let box = try? AES.GCM.SealedBox(combined: data),
              let text = try? AES.GCM.open(box, using: key, authenticating: Data(id.uuidString.utf8)) else { throw ClientError("打不开：钥匙和保险箱不匹配。") }
        return String(decoding: text, as: UTF8.self)
    }
    func mark(_ text: String) -> String { HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key).prefix(12).map { String(format: "%02x", $0) }.joined() }
}

/// Reads logins out of text. Works on this Mac only; what it finds is never printed or sent.
public enum CredentialFinder {
    private static func pattern(_ text: String) -> NSRegularExpression { try! NSRegularExpression(pattern: text) }
    private static let block = pattern(#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]+?-----END [A-Z ]*PRIVATE KEY-----"#)
    private static let sshpass = pattern(#"(?i)sshpass\s+-p\s*(?:'([^'\n]+)'|"([^"\n]+)"|([^\s'"]+))"#)
    private static let worded = pattern(#"(?i)(?:密码|口令|passw(?:or)?d|passphrase|\bpwd|\bpw)["'`*]*\s*(?:是|为|is\b)?\s*[:=：]?[\s"'`*]*([!-~]{4,64})"#)
    private static let token = pattern(#"\b((?:sk|ghp|gho|github_pat|xox[abprs]|hf|glpat)[-_][A-Za-z0-9_-]{12,}|AKIA[0-9A-Z]{16})\b"#)
    private static let named = pattern(#"(?i)(?:secret|token|api[_-]?key|access[_-]?key|密钥)["'`*]*\s*(?:是|为|[:=：])[\s"'`*]*([A-Za-z0-9+/_.=-]{16,})"#)
    private static let inside = pattern(#"://([^/\s:@'"]+):([^/\s@'"]+)@([\w.-]+)(?::(\d+))?"#)
    private static let proxy = pattern(#"(?i)\b(?:ssr?|vmess|vless|trojan|hysteria2?|tuic)://[!-~]{12,}"#)
    private static let login = pattern(#"(?<![\w.@/:-])([A-Za-z_][\w.-]{0,40})@((?:\d{1,3}\.){3}\d{1,3}|[A-Za-z][\w-]*(?:\.[\w-]+)*)(?::(\d{2,5})\b)?"#)
    private static let address = pattern(#"(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?![\d.])"#)
    private static let port = pattern(#"(?:\s-[pP]\s*|端口\s*[:：是为]?\s*|[Pp]ort\s*[:=]?\s*)(\d{2,5})\b"#)
    private static let shell = pattern(#"(?m)^.*\bssh\s[^\n]*@[^\n]*\n\s*([!-~]{6,40})\s*$"#)

    public static func find(_ text: String, source: Credential.Source, typed: Bool = true) -> [Finding] {
        guard SessionCatalog.holdsSecret(text) || typed && text.contains("ssh ") else { return [] }
        let all = text as NSString, range = NSRange(location: 0, length: all.length)
        var found: [Finding] = [], taken: [NSRange] = []
        func add(_ kind: Credential.Kind, _ value: NSRange, _ login: (host: String, port: String, user: String)? = nil) {
            guard value.location != NSNotFound, !taken.contains(where: { NSIntersectionRange($0, value).length > 0 }) else { return }
            var word = all.substring(with: value)
            if kind == .password {
                word = word.trimmingCharacters(in: CharacterSet(charactersIn: "'\"`*"))
                while let last = word.last, ",;".contains(last) || ")".contains(last) && !word.contains("(") || last == "." && word.count > 6 { word.removeLast() }
                word = word.trimmingCharacters(in: CharacterSet(charactersIn: "'\"`*"))
            }
            guard kind == .key || plausible(word, kind) else { return }
            taken.append(value)
            let place = login ?? (kind == .password ? nearest(all, value) : ("", "", ""))
            let finding = Finding(kind, word, host: place.host, port: place.port, user: place.user, source: source)
            if !found.contains(finding) { found.append(finding) }
        }
        func each(_ pattern: NSRegularExpression, _ body: (NSTextCheckingResult) -> Void) { pattern.matches(in: text, range: range).forEach(body) }
        func part(_ match: NSTextCheckingResult, _ i: Int) -> String { match.range(at: i).location == NSNotFound ? "" : all.substring(with: match.range(at: i)) }
        each(block) { add(.key, $0.range) }
        each(proxy) { add(.link, $0.range) }
        each(inside) { add(.password, $0.range(at: 2), (part($0, 3).lowercased(), part($0, 4), part($0, 1))) }
        each(sshpass) { m in if let i = (1...3).first(where: { m.range(at: $0).location != NSNotFound }) { add(.password, m.range(at: i)) } }
        each(token) { add(.token, $0.range(at: 1)) }
        each(named) { add(.token, $0.range(at: 1)) }
        each(worded) { add(.password, $0.range(at: 1)) }
        // "ssh root@host", and the password on the next line as it was typed.
        if typed { each(shell) { m in if strong(part(m, 1)) { add(.password, m.range(at: 1)) } } }
        return found
    }

    static func maskLoginLines(_ text: String) -> String {
        let source = text as NSString, result = NSMutableString(string: text)
        for match in shell.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let range = match.range(at: 1)
            if strong(source.substring(with: range)) { result.replaceCharacters(in: range, with: "〔登录信息已隐去〕") }
        }
        return result as String
    }

    private static func strong(_ word: String) -> Bool {
        word.contains(where: \.isNumber) && word.contains { $0.isLetter || "!@#$%^&*".contains($0) } && !"/~-.$".contains(word.first!) && !word.contains("/") && !word.contains("@") && !word.contains(":")
    }

    /// Code, placeholders and file names follow the word "password" more often than passwords do.
    static func plausible(_ word: String, _ kind: Credential.Kind) -> Bool {
        let lower = word.lowercased()
        guard word.count >= (kind == .password ? 4 : 12) else { return false }
        if ["xxx", "***", "your", "example", "placeholder", "changeme", "getenv", "environ", "redacted", "…", "...", "${", "$(", "{{", "<", ">", "\\n"].contains(where: lower.contains) { return false }
        guard kind == .password || kind == .token else { return true }
        guard word.contains(where: \.isNumber) || kind == .password && word.contains(where: { "!@#$%^&*".contains($0) }) else { return false }
        guard kind == .password else { return true }
        if word.hasPrefix("$") || word.hasPrefix("-") || word.hasPrefix("/") || word.hasPrefix("~") || word.contains("://") || word.contains("](") || word.hasPrefix("[") || word.hasPrefix("{") { return false }
        if word.contains("=") && !word.hasSuffix("=") || word.contains("(") || word.hasPrefix("@") || word.hasPrefix("`") { return false }
        if word.wholeMatch(of: /(\d{1,3}\.){3}\d{1,3}(:\d+)?/) != nil || word.contains("@") && login.firstMatch(in: word, range: NSRange(word.startIndex..., in: word)) != nil { return false }
        return word.wholeMatch(of: /[\w.-]+\.(py|md|txt|json|ya?ml|sh|swift|ts|js|conf|cfg|env|pem|key|log|html)(:\d+)?/) == nil
    }

    private static func nearest(_ text: NSString, _ value: NSRange) -> (host: String, port: String, user: String) {
        let start = max(0, value.location - 300), near = NSRange(location: start, length: min(text.length, value.upperBound + 200) - start)
        // The same line first, then what was said before, then what follows.
        func distance(_ r: NSRange) -> Int {
            let between = r.location < value.location ? NSRange(location: r.upperBound, length: max(0, value.location - r.upperBound)) : NSRange(location: value.upperBound, length: max(0, r.location - value.upperBound))
            return between.length + 400 * (text.substring(with: between).contains("\n") ? 1 : 0) + (r.location > value.location ? 100 : 0)
        }
        func closest(_ pattern: NSRegularExpression) -> NSTextCheckingResult? {
            pattern.matches(in: text as String, range: near).filter { NSIntersectionRange($0.range, value).length == 0 }.min { distance($0.range) < distance($1.range) }
        }
        func number(near r: NSRange) -> String {
            let line = text.lineRange(for: r)
            return port.firstMatch(in: text as String, range: line).map { text.substring(with: $0.range(at: 1)) } ?? ""
        }
        let byName = closest(login), byNumber = closest(address)
        if let m = byName, byNumber == nil || distance(m.range) <= distance(byNumber!.range) || NSIntersectionRange(m.range, byNumber!.range).length > 0 {
            let given = m.range(at: 3).location == NSNotFound ? "" : text.substring(with: m.range(at: 3))
            return (text.substring(with: m.range(at: 2)).lowercased(), given.isEmpty ? number(near: m.range) : given, text.substring(with: m.range(at: 1)))
        }
        if let m = byNumber { return (text.substring(with: m.range), number(near: m.range), "") }
        return ("", "", "")
    }
}

/// What this Mac already knows about the machines the user works on.
public struct KnownHost: Equatable, Sendable {
    public var names: [String]
    public let address, port, user: String
    public let keys: [String]

    public static func read(_ config: String) -> [KnownHost] {
        var result: [KnownHost] = [], names: [String] = [], fields: [String: [String]] = [:]
        func close() {
            let plain = names.filter { !$0.contains("*") && !$0.contains("?") && !$0.hasPrefix("!") }
            if let first = plain.first {
                result.append(KnownHost(names: plain, address: (fields["hostname"]?.first ?? first).lowercased(), port: fields["port"]?.first ?? "22",
                                        user: fields["user"]?.first ?? "", keys: fields["identityfile"] ?? []))
            }
            (names, fields) = ([], [:])
        }
        for line in config.split(whereSeparator: \.isNewline) {
            let parts = line.trimmingCharacters(in: .whitespaces).split(maxSplits: 1) { $0 == " " || $0 == "\t" || $0 == "=" }.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t=\"")) }
            guard parts.count == 2, !parts[0].hasPrefix("#") else { continue }
            let key = parts[0].lowercased()
            if key == "host" || key == "match" { close(); if key == "host" { names = parts[1].split(separator: " ").map(String.init) } }
            else { fields[key, default: []].append(parts[1]) }
        }
        close()
        return result
    }
}
