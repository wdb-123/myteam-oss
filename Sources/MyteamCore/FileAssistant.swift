import Foundation

/// Recognition is local. Only the result (never OCR text or a screenshot)
/// goes back through the employee MCP connection.
package enum FileAssistant {
    package static func normalize(_ label: String) -> String {
        label.lowercased().filter { !$0.isWhitespace }
    }
    package static func matches(_ title: String) -> Bool {
        ["文件传输助手","檔案傳輸助手","文件傳輸助手","filetransfer","filetransferassistant"].contains(normalize(title))
    }
    package static func requested(in instruction: String) -> Bool {
        let task = normalize(instruction)
        return ["文件传输助手","檔案傳輸助手","文件傳輸助手","filetransfer","filehelper"].contains { task.contains($0) }
    }
    package static func permitsSend(file:String, preview:[String], assistant:Bool, sendCount:Int) -> Bool {
        guard assistant, sendCount == 1 else { return false }
        let names = preview.map(normalize)
        return names.filter { $0 == normalize(file) }.count == 1 &&
            !names.contains(where: { ["登录","重新登录","loginagain","accountsecurity","账号安全"].contains(where:$0.contains) })
    }
}
