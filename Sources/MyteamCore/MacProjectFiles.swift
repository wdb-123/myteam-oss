import Foundation
import CryptoKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

/// A local grant belongs to this Mac, not to an employee, model or chat thread.
/// The guest gets only MCP results, never access to the desktop or a host shell.
package struct MacProjectFiles {
    package static let key = "sharedDevelopmentProjects"
    package static let variable = "MYTEAM_PROJECT_SCOPE"
    package let roots: Set<String>
    private let imageSSH: Bool
    package init(roots: Set<String>, imageSSH: Bool = false) {
        self.roots = roots
        self.imageSSH = imageSSH
    }

    package static func includes(_ path: String, in roots: Set<String>) -> Bool {
        roots.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    package static func validRoot(_ path: String) -> Bool {
        let home = NSHomeDirectory()
        return !["/","/Users","/Volumes","/System","/Library","/private","/Applications",home,
                 home + "/Desktop",home + "/Documents",home + "/Downloads",home + "/Library"].contains(path)
            && !path.split(separator: "/").contains(where: { $0.hasPrefix(".") })
            && EmployeeAccess.canGrant(in: path)
    }

    package static func discovered(home: URL) throws -> Set<String> {
        let scan = try LocalProjectIndex.scan(home: home)
        let candidates = scan.items.filter { item in
            item.markers.contains { !["已关联","版本目录","项目资料","本机会话","README","多版本工程","员工工作目录"].contains($0) }
                && validRoot(item.id)
        }.map(\.id).sorted()
        var roots = Set<String>()
        for path in candidates where !includes(path, in: roots) { roots.insert(path) }
        return roots
    }

    var tool: [String: Any] {
        let string = ["type":"string"]
        let fetch = imageSSH && MacSSH.shared
        let actions = ["projects","list","read","create","mkdir","write","edit"] + (fetch ? ["fetchImage"] : [])
        let hint = fetch ? "远端生成的图片先用 fetchImage 从 Mac 共用 SSH 主机 host 取回，remotePath 填远端绝对路径，path 填 Mac 授权项目中要新建的图片绝对路径。成功后在回复里用 ![说明](<Mac绝对路径>) 展示。" : ""
        return ["name":"myteam_projects",
                "description":"在 Mac 已授权的开发项目间工作，无需在 Cage 挂载。projects 用 query 查目录。其余操作用绝对 path。list 列目录，read 读 UTF-8，按 offset 字节分页；create 新建文件，mkdir 新建目录，write 覆盖须带 read 返回的 version，edit 精确替换唯一 old 为 content。写入后可 read 核实。" + hint,
                "inputSchema":["type":"object","required":["action"],"additionalProperties":false,
                    "properties":["action":["type":"string","enum":actions], "host":string,"remotePath":string,
                                  "query":string,"path":string,"version":string,"old":string,"content":string,
                                  "offset":["type":"integer","minimum":0]] as [String:Any]] as [String:Any]]
    }

    private static func allowed(_ name: String) -> Bool {
        let lower = name.lowercased()
        return ![".git",".ssh",".aws",".gnupg",".keychain",".netrc",".npmrc",".pypirc","id_ed25519","id_rsa"].contains(lower)
            && !lower.hasPrefix(".env") && !lower.hasSuffix(".pem") && !lower.hasSuffix(".p12")
    }

    package func deliveryFile(_ path:String) throws -> URL {
        let url = URL(fileURLWithPath:path)
        let parts = path.split(separator:"/")
        guard path.hasPrefix("/"), !path.utf8.contains(0), !parts.contains("."), !parts.contains(".."),
              parts.allSatisfy({ Self.allowed(String($0)) }), !url.lastPathComponent.hasPrefix("."),
              url.standardizedFileURL.path == path, url.resolvingSymlinksInPath().path == path,
              roots.contains(where:{ Self.validRoot($0) && path.hasPrefix($0 + "/") }) else {
            throw ClientError("只支持授权项目内的普通文件。")
        }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, FileManager.default.isReadableFile(atPath:path) else {
            throw ClientError("文件不可读、为空或不是独立文件。")
        }
        return url
    }

    func call(_ input: [String:Any]) throws -> String {
        let action = input["action"] as? String ?? ""
        let offset = max(0, input["offset"] as? Int ?? 0)
        func json(_ value: [String:Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes]), as: UTF8.self)
        }
        func page(_ names: [String]) throws -> String {
            let results = names.sorted().dropFirst(offset).prefix(150)
            return try json(["items":Array(results),"total":names.count,"nextOffset":offset + results.count])
        }
        if action == "projects" {
            let query = input["query"] as? String ?? ""
            return try page(roots.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) })
        }
        guard let raw = input["path"] as? String, raw.hasPrefix("/"), !raw.utf8.contains(0),
              !raw.split(separator:"/").contains(where: { $0 == ".." || $0 == "." }) else {
            throw ClientError("请使用 Mac 项目的完整绝对路径。")
        }
        let url = URL(fileURLWithPath: raw).standardizedFileURL
        let path = url.path
        guard Self.includes(path, in: roots), let root = roots.first(where: { path == $0 || path.hasPrefix($0 + "/") }),
              Self.validRoot(root) else {
            throw ClientError("此目录未授权。请在「AI 状态 → 连接设置」添加项目，所有员工共用。")
        }
        guard path.dropFirst(root.count).split(separator:"/").allSatisfy({ Self.allowed(String($0)) }) else {
            throw ClientError("此路径包含凭据或版本库内部文件。")
        }
        func failure() -> ClientError { ClientError("项目文件操作失败：\(String(cString: strerror(errno)))") }
        let folder = action == "list" ? path : url.deletingLastPathComponent().path
        guard action == "list" || path != root else { throw ClientError("请指定项目内的文件。") }
        // Foundation presents /private/var and /private/tmp as /var and /tmp on macOS.
        // Resolve the granted root only. Never follow a link supplied inside the project.
        guard let resolved = realpath(root, nil) else { throw failure() }
        defer { free(resolved) }
        let physical = String(cString: resolved)
        guard physical == root || (physical == "/private" + root &&
              (root.hasPrefix("/var/") || root.hasPrefix("/tmp/"))) else { throw ClientError("项目目录已变化，请重新选择。") }
        let dir = open(physical + folder.dropFirst(root.count), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard dir >= 0 else { throw failure() }
        defer { close(dir) }
        if action == "list" {
            guard let stream = fdopendir(dup(dir)) else { throw failure() }
            defer { closedir(stream) }
            var names = [String]()
            while let entry = readdir(stream) {
                let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
                if name != "." && name != ".." && Self.allowed(name) {
                    names.append(name + (entry.pointee.d_type == DT_DIR ? "/" : ""))
                }
            }
            return try page(names)
        }
        let leaf = url.lastPathComponent
        if action == "mkdir" {
            guard mkdirat(dir, leaf, 0o755) == 0 else { throw failure() }
            return try json(["created":path])
        }
        func version(_ data: Data) -> String { Data(SHA256.hash(data: data)).base64EncodedString() }
        guard ["read","write","edit","create","fetchImage"].contains(action) else { throw ClientError("不支持的项目操作。") }
        var fetched: Data?
        if action == "fetchImage" {
            guard imageSSH, MacSSH.shared, let host = input["host"] as? String, let target = MacSSH(host),
                  let remote = input["remotePath"] as? String, remote.hasPrefix("/"), !remote.utf8.contains(0),
                  let format = UTType(filenameExtension: url.pathExtension),
                  [UTType.png,.jpeg,.webP,.gif,.heic,.tiff].contains(format) else {
                throw ClientError("取图需要本次任务的共用 SSH 授权、主机、远端绝对路径和本机图片路径。")
            }
            let quoted = "'" + remote.replacingOccurrences(of:"'", with:"'\\''") + "'"
            let bytes = try ProjectSSH.runSSH(target.arguments + ["test -f \(quoted) && cat \(quoted)"], image:true)
            guard MacSSH.shared, let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  CGImageSourceGetType(source) as String? == format.identifier,
                  CGImageSourceGetStatus(source) == .statusComplete,
                  CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,
                      kCGImageSourceThumbnailMaxPixelSize:64] as CFDictionary) != nil else {
                throw ClientError("图片不完整、格式与后缀不符或 SSH 已停用。")
            }
            fetched = bytes
        }
        if action != "read" {
            guard flock(dir, LOCK_EX | LOCK_NB) == 0 else { throw ClientError("项目目录正在写入，请稍后重试。") }
        }
        var old = Data()
        var mode: mode_t = 0o644
        let creating = action == "create" || fetched != nil
        if !creating {
            let fd = openat(dir, leaf, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { throw failure() }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  info.st_size <= 32 * 1024 * 1024 else { throw ClientError("需要不超过 32 MB 的普通项目文件。") }
            mode = info.st_mode & 0o777
            old = try handle.readToEnd() ?? Data()
            if action == "read" {
                guard offset <= old.count else { throw ClientError("读取位置超出文件长度。") }
                var end = min(old.count, offset + 32768)
                while end < old.count && end > offset && old[end] & 0xc0 == 0x80 { end -= 1 }
                guard let text = String(data: old[offset..<end], encoding: .utf8) else { throw ClientError("请读取 UTF-8 文本。") }
                return try json(["content":text,"version":version(old),"nextOffset":end,"bytes":old.count])
            }
            guard let v = input["version"] as? String, v == version(old) else { throw ClientError("请先 read 并使用最新 version，未覆盖文件。") }
        }
        guard var text = fetched == nil ? input["content"] as? String : "" else { throw ClientError("缺少 content。") }
        if action == "edit" {
            guard let source = String(data: old, encoding: .utf8), let match = input["old"] as? String,
                  !match.isEmpty, let range = source.range(of: match, options: .literal),
                  source[range.upperBound...].range(of: match, options: .literal) == nil else { throw ClientError("old 须精确匹配一处。") }
            text = source.replacingCharacters(in: range, with: text)
        }
        let data = fetched ?? Data(text.utf8)
        guard data.count <= 32 * 1024 * 1024 else { throw ClientError("项目文本文件不能超过 32 MB。") }
        let temporary = ".myteam-" + UUID().uuidString
        let out = openat(dir, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard out >= 0 else { throw failure() }
        defer { close(out); unlinkat(dir, temporary, 0) }
        try FileHandle(fileDescriptor: out, closeOnDealloc: false).write(contentsOf: data)
        guard fchmod(out, mode) == 0, renameatx_np(dir, temporary, dir, leaf, creating ? UInt32(RENAME_EXCL) : 0) == 0 else { throw failure() }
        return try json(["path":path,"bytes":data.count,"version":version(data)])
    }
}
