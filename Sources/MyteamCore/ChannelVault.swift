import Foundation
import Security

/// Only non-secret platform identifiers and account aliases are searchable.
public enum ChannelVault {
    private static func item(_ service: String, _ alias: String? = nil) -> [CFString:Any] {
        var query: [CFString:Any] = [
            kSecClass:kSecClassGenericPassword,
            kSecAttrService:"local.myteam.staff.channel.v1." + service,
            kSecAttrSynchronizable:false
        ]
        if let alias { query[kSecAttrAccount] = alias }
        return query
    }

    private static func failure(_ code: OSStatus) -> ClientError {
        switch code {
        case errSecItemNotFound: ClientError("钥匙串没有此账号，请重新连接。")
        case errSecDuplicateItem: ClientError("该代号已绑定，请使用其他代号或在原账号上更新。")
        case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed:
            ClientError("钥匙串访问被取消或锁定。请解锁后重试。")
        default: ClientError("无法访问 Mac 钥匙串（\(code)）。")
        }
    }

    package static func accounts(_ service: String) -> [String] {
        var q = item(service), result: CFTypeRef?
        q[kSecReturnAttributes] = true
        q[kSecMatchLimit] = kSecMatchLimitAll
        guard SecItemCopyMatching(q as CFDictionary,&result) == errSecSuccess,
              let items = result as? [[CFString:Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount] as? String }.filter(ChannelPlan.validAlias).sorted()
    }

    package static func read(_ service: String, _ alias: String) throws -> Data {
        var q = item(service,alias), result: CFTypeRef?
        q[kSecReturnData] = true
        let status = SecItemCopyMatching(q as CFDictionary,&result)
        guard status == errSecSuccess, let data = result as? Data else { throw failure(status) }
        return data
    }

    package static func save(_ data: Data, _ service: String, _ alias: String, replace: Bool = false) throws {
        guard ChannelPlan.validAlias(alias), !data.isEmpty else { throw ClientError("账号代号无效或凭证为空。") }
        var q = item(service,alias)
        q[kSecValueData] = data
        q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var status = SecItemAdd(q as CFDictionary,nil)
        if replace && status == errSecDuplicateItem {
            status = SecItemUpdate(item(service,alias) as CFDictionary,[kSecValueData:data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw failure(status) }
        guard try read(service,alias) == data else { throw ClientError("钥匙串回读校验失败。") }
    }

    package static func remove(_ service: String, _ alias: String) throws {
        guard ChannelPlan.validAlias(alias) else { throw ClientError("账号代号无效。") }
        let status = SecItemDelete(item(service,alias) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
    }

    public static func selfTest() throws {
        let id = UUID().uuidString.replacingOccurrences(of:"-",with:"")
        let data = Data(repeating:65,count:24576)
        try save(data,"test",id)
        defer { try? remove("test",id) }
        guard accounts("test").contains(id) else { throw ClientError("钥匙串账号索引验证失败") }
        try save(Data([0,1,2]),"test",id,replace:true)
        try remove("test",id)
        guard !accounts("test").contains(id) else { throw ClientError("测试项清理失败") }
    }
}
