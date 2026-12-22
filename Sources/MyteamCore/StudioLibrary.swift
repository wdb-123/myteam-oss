import Foundation
import UniformTypeIdentifiers

/// Daily increments are deliberately separate from mutable lifetime counters.
public struct StudioDay: Equatable, Codable, Sendable {
    public var views, interactions, leads, qualified: Int?
    public var cost: Decimal?
    public var memo = ""
    public init() {}
    public func validate() throws {
        guard [views,interactions,leads,qualified].allSatisfy({ (0...999_999_999_999).contains($0 ?? 0) }),
              (cost ?? 0) >= 0 else { throw ClientError("请输入非负数字。") }
        if let qualified, qualified > (leads ?? -1) { throw ClientError("有效线索不能超过当日新增线索，请同时填新增数。") }
    }
    public static func key(_ day: Date) -> String {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = .current
        let c = calendar.dateComponents([.year,.month,.day],from:day)
        return String(format:"%04d-%02d-%02d",c.year!,c.month!,c.day!)
    }
    public static func total(_ rows: [Self]) -> Self {
        func sum<T:AdditiveArithmetic>(_ path:KeyPath<Self,T?>) -> T? {
            let values = rows.compactMap { $0[keyPath:path] }
            return !values.isEmpty && values.count == rows.count ? values.reduce(.zero,+) : nil
        }
        var result = Self()
        result.views = sum(\.views)
        result.interactions = sum(\.interactions)
        result.leads = sum(\.leads)
        result.qualified = sum(\.qualified)
        result.cost = sum(\.cost)
        return result
    }
}

public struct StudioAsset: Identifiable, Equatable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case video = "视频", image = "图片", reference = "参考", film = "成片", voice = "配音" }
    public let id: UUID
    public let kind: Kind
    public let name: String
    public let created: Date
    public let owner: UUID
    public init(kind:Kind,name:String,owner:UUID) {
        id = UUID(); self.owner = owner; self.name = name; self.kind = kind; created = Date()
    }
}

public struct StudioLibrary: Sendable {
    public let folder: URL
    public init(folder:URL = URL.applicationSupportDirectory.appendingPathComponent("Myteam/Studio")) { self.folder = folder }
    public func url(_ asset: StudioAsset) -> URL {
        let ext = (asset.name as NSString).pathExtension.lowercased()
        let suffix = ext.range(of:"^[a-z0-9]{1,10}$",options:.regularExpression) == nil ? "bin" : ext
        return folder.appendingPathComponent(asset.owner.uuidString).appendingPathComponent(asset.id.uuidString+"."+suffix)
    }
    public func prepare(_ asset:StudioAsset) throws -> URL {
        let target = url(asset)
        try FileManager.default.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        return target
    }
    public func importing(_ urls:[URL],owner:UUID,as kind:StudioAsset.Kind? = nil) async throws -> [StudioAsset] {
        var copied: [StudioAsset] = []
        do {
            for file in urls {
                let attr = try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                guard attr.isRegularFile == true, attr.isSymbolicLink != true, (attr.fileSize ?? 0) > 0,
                      let type = UTType(filenameExtension:file.pathExtension),
                      kind == .voice ? type.conforms(to:.audio) : (type.conforms(to:.image) || type.conforms(to:.movie)),
                      kind != .film || type.conforms(to:.mpeg4Movie),
                      kind != .reference || type.conforms(to:.movie)
                else { throw ClientError("请选择本机图片或视频文件；成片须为 MP4，参考片须为视频，配音须为音频。") }
                let asset = StudioAsset(kind:kind ?? (type.conforms(to:.image) ? .image : .video),name:file.lastPathComponent,owner:owner)
                let destination = try prepare(asset)
                try FileManager.default.copyItem(at:file,to:destination)
                copied.append(asset)
                try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:destination.path)
            }
            return copied
        } catch {
            for asset in copied { try? FileManager.default.removeItem(at:url(asset)) }
            throw error
        }
    }
}
