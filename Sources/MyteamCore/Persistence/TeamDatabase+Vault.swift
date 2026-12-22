import Foundation
import MyteamSQLite

extension TeamDatabase {
    private static let vaultCheck = UUID(uuidString: "00000000-0000-4000-8000-00006D797465")!

    /// Nil: no vault yet. False: it was sealed with another key.
    public func vaultFits(_ key: VaultKey) throws -> Bool? {
        guard let check = try first("SELECT value FROM vault_meta WHERE key='check'") else { return nil }
        return (try? key.open(check, for: Self.vaultCheck)) == "myteam"
    }
    public var hasVault: Bool { get throws { try first("SELECT 1 FROM vault_meta WHERE key='check'") != nil } }
    public func startVault(_ key: VaultKey) throws {
        try sql("INSERT INTO vault_meta VALUES('check',?)", [try key.seal("myteam", for: Self.vaultCheck)])
    }
    private func fits(_ key: VaultKey) throws { guard try vaultFits(key) == true else { throw ClientError("钥匙和保险箱不匹配，请输入恢复码。") } }

    public func credentials() throws -> [Credential] {
        var items: [Credential] = []
        try sql("SELECT data FROM vault_items ORDER BY rowid") { items.append(try self.decode($0[0])) }
        return items
    }
    public func secret(of id: UUID, _ key: VaultKey) throws -> String {
        guard let sealed = try first("SELECT sealed FROM vault_items WHERE id=?", [id.uuidString]) else { throw ClientError("这一项已经不在了。") }
        return try key.open(sealed, for: id)
    }
    public func update(_ items: [Credential]) throws {
        try transaction { for item in items { try sql("UPDATE vault_items SET data=? WHERE id=?", [try json(item), item.id.uuidString]) } }
    }

    /// Nothing the user has decided is changed. Returns how many are new.
    @discardableResult public func collect(_ findings: [Finding], _ key: VaultKey, state: Credential.State = .found) throws -> Int {
        try fits(key)
        var items = try credentials(), added = 0
        try transaction {
            // Those with a machine and a login name first, so that a bare mention elsewhere joins them.
            func gaps(_ found: Finding) -> Int { (found.host.isEmpty ? 2 : 0) + (found.user.isEmpty ? 1 : 0) }
            for found in findings.sorted(by: { gaps($0) < gaps($1) }) {
                let mark = key.mark(found.value), origin = "\(found.user)@\(found.host)"
                let same = items.indices.filter { items[$0].mark == mark }
                let known = same.first { items[$0].origin == origin } ?? same.first { items[$0].state == .ignored || found.host.isEmpty }
                    ?? same.first { items[$0].host == found.host && (found.user.isEmpty || items[$0].user == found.user) }
                if let i = known {
                    if state == .kept, items[i].state != .kept { items[i].state = .kept }
                    else if items[i].sources.contains(where: { $0.talk == found.source.talk && $0.title == found.source.title && ($0.date ?? .distantPast) >= (found.source.date ?? .distantPast) }) { continue }
                    items[i].sources.removeAll { $0.talk == found.source.talk && $0.title == found.source.title }
                    items[i].sources.append(found.source)
                    if items[i].port.isEmpty, items[i].origin == origin { items[i].port = found.port }
                    try sql("UPDATE vault_items SET data=? WHERE id=?", [try json(items[i]), items[i].id.uuidString])
                } else {
                    let item = Credential(id: UUID(), kind: found.kind, state: found.kind == .key ? .kept : state, host: found.host, port: found.port, user: found.user, note: "", sources: [found.source], mark: mark, origin: origin)
                    try sql("INSERT INTO vault_items VALUES(?,?,?)", [item.id.uuidString, try json(item), try key.seal(found.value, for: item.id)])
                    items.append(item); added += 1
                }
            }
        }
        return added
    }
}
