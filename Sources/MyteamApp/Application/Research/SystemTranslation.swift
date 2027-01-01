import Foundation
import Translation
import MyteamCore

/// The phone's tap-to-translate fallback: Apple's on-device translation, free and offline,
/// never an AI engine. Needs macOS 26 and the English and Chinese languages installed.
enum SystemTranslation {
    static let limit = 4000

    static func chinese(_ text: String) async throws -> String {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, source.count <= limit else { throw ClientError("这段文字为空或太长。") }
        guard #available(macOS 26.0, *) else { throw ClientError("Mac 需要 macOS 26 才能翻译单段文字。") }
        let session = TranslationSession(installedSource: Locale.Language(identifier: "en"),
                                         target: Locale.Language(identifier: "zh-Hans"))
        do {
            let answer = try await session.translate(source).targetText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !answer.isEmpty else { throw ClientError("Mac 系统翻译没有返回结果。") }
            return answer
        } catch let error as ClientError {
            throw error
        } catch {
            throw ClientError("Mac 系统翻译不可用。请在 Mac「系统设置 › 通用 › 语言与地区 › 翻译语言」下载英语和简体中文。")
        }
    }
}
