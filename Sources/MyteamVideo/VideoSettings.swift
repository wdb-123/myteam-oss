import Foundation
import MyteamCore

package struct VideoSettings {
    package var duration: Int
    package var vertical: Bool
    package var cloud: Bool

    package init(draft: Campaign, cloud: Bool) {
        duration = draft.studioDuration ?? 30
        vertical = draft.portrait ?? true
        self.cloud = cloud
    }

    /// Respect explicit picker changes until the user adds a new instruction.
    package mutating func updateBrief(_ value: String, draft: inout Campaign) {
        let previous = draft.brief ?? ""
        for n in [12,30,60] {
            let pattern = "(?<![0-9])\(n)\\s*(秒|s\\b)"
            if value.range(of:pattern,options:.regularExpression) != nil,
               previous.range(of:pattern,options:.regularExpression) == nil { duration = n }
        }
        if value.contains("横屏") && !previous.contains("横屏") { vertical = false }
        if value.contains("竖屏") && !previous.contains("竖屏") { vertical = true }
        draft.brief = value
    }

    package static func importing(_ reply: String, into draft: inout Campaign) {
        draft.script = reply
        for line in reply.components(separatedBy:.newlines) {
            if line.hasPrefix("标题：") { draft.title = String(line.dropFirst(3)) }
            if line.hasPrefix("文案：") { draft.caption = String(line.dropFirst(3)) }
        }
    }

    package static func copy(of draft: Campaign) -> Campaign {
        var item = Campaign(project:draft.project)
        item.brief = draft.brief
        item.title = draft.title + " 副本"
        item.caption = draft.caption; item.assets = draft.assets ?? []; item.sourceIDs = draft.sourceIDs
        item.referenceID = draft.referenceID; item.selectedFilm = draft.selectedFilm; item.voiceID = draft.voiceID; item.narrationSRT = draft.narrationSRT
        return item
    }

    private func planner(member: Role?, engine: Engine?) throws -> StudioDirector.Planner? {
        guard cloud, let member else { return nil }
        guard let engine, let executable = engine.installed else { throw ClientError("请先配置市场成员的 AI，或选本机模式。") }
        let client = AgentClient(engine:engine,executable:executable)
        return { text in
            let fm = FileManager.default
            let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            defer { try? fm.removeItem(at:folder) }
            return try await client.run(Assignment(role:member,instruction:text),directory:folder.resolvingSymlinksInPath().path,thread:nil,timeout:.seconds(120)).text
        }
    }

    /// `keepOrder` re-cuts in the user's own shot order: no AI planning, title and copy untouched.
    package func render(draft: Campaign, inputs: [StudioAsset], reference: StudioAsset?, voice: StudioAsset? = nil,
                        library: StudioLibrary, member: Role?, engine: Engine?, keepOrder: Bool = false) async throws -> (Campaign, StudioAsset) {
        var draft = draft
        let brief = (draft.brief ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let output = StudioAsset(kind:.film,name:"\(String(draft.title.prefix(32))) · \(duration)s.mp4",owner:draft.id)
        let url = try library.prepare(output)
        let result = try await StudioDirector.render(brief:brief,sources:inputs,reference:reference,library:library,
            seconds:duration,vertical:vertical,to:url,planner:keepOrder ? nil : try planner(member: member, engine: engine),
            voice:voice,notes:draft.script,subtitles:draft.narrationSRT)
        draft.shots = result.shots
        if cloud && member != nil && !keepOrder {
            draft.title = result.title
            draft.caption = result.caption
            // A script the user brought in from the project stays; the AI cards only fill an empty one.
            if draft.script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draft.script = result.cards.joined(separator:"\n") }
        }
        return (draft, output)
    }
}
