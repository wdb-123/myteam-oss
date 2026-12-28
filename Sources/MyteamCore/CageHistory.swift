import Foundation

/// Run only after the user confirms specific mounts. Project roots are arguments,
/// never executable text. Return only the latest complete exchange per session.
package enum CageHistory {
    package static let reader = #"""
import json,re,sys
from pathlib import Path
home=Path.home()
config=home/".local/share/workbench/claude-accounts"/sys.argv[1]/"config"
if config.resolve()!=config or not config.is_dir():
    sys.exit(2)
base=config/"projects"
out=[]
size=0
skipped=0
for folder in sys.argv[2:]:
    root=base/re.sub(r'[^a-zA-Z0-9-]', '-', folder)
    if root.resolve()!=root: continue
    for file in root.glob("*.jsonl"):
        if file.is_symlink() or not file.is_file(): continue
        ask=None
        last=None
        with file.open("rb") as stream:
            for raw in stream:
                if len(raw)>1048576: continue
                try: row=json.loads(raw)
                except (ValueError,UnicodeError): continue
                if not isinstance(row,dict) or row.get("isSidechain"): continue
                if row.get("entrypoint")=="sdk-cli":
                    last=None
                    break
                if row.get("cwd")!=folder:
                    ask=None
                    continue
                msg=row.get("message")
                if not isinstance(msg,dict): continue
                content=msg.get("content")
                if isinstance(content,list):
                    content=" ".join(b["text"] for b in content if isinstance(b,dict) and b.get("type")=="text" and isinstance(b.get("text"),str))
                if not isinstance(content,str) or not content.strip(): continue
                if row.get("type")=="user" and not row.get("isMeta"):
                    ask=content
                if row.get("type")=="assistant" and ask and msg.get("stop_reason") not in ("tool_use","max_tokens"):
                    last=dict(folder=folder,id=file.stem,user=ask,reply=content,changed=file.stat().st_mtime)
        if last:
            n=len(json.dumps(last))
            if n>64000 or size+n>3800000:
                skipped+=1
                continue
            size+=n
            out.append(last)
print(json.dumps(dict(items=out,skipped=skipped)))
"""#

    private struct Batch: Decodable {
        struct Row: Decodable { let folder, id, user, reply: String; let changed: TimeInterval }
        let items: [Row]
        let skipped: Int
    }

    package static func save(_ data: Data, roots: Set<String>, database: TeamDatabase, excluded: Set<String>) throws -> Int {
        let batch = try JSONDecoder().decode(Batch.self, from: data)
        var skipped = batch.skipped
        for row in batch.items {
            try Task.checkCancellation()
            guard roots.contains(row.folder), let id = UUID(uuidString: row.id),
                  FirstImport.excerpt(row.user) != nil, FirstImport.excerpt(row.reply) != nil else { skipped += 1; continue }
            let date = Date(timeIntervalSince1970: row.changed)
            let turn = SessionCatalog.redacted(.init(key: "latest-\(row.changed)", user: row.user, reply: row.reply, date: date))
            guard var session = SessionCatalog.describe(.claude, "cage-" + id.uuidString, folder: row.folder, remote: false,
                changed: date, [turn], stamp: ToolSession.rules + "cage-\(row.changed)"),
                session.discoverable, !excluded.contains(session.id) else { skipped += 1; continue }
            session.latestAnswerKey = turn.key
            try database.keep(session, [turn])
        }
        return skipped
    }
}
