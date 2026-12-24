import Foundation
import MyteamCore
import AVFoundation

/// No model session: a test CLI launches the real Codex sandbox and exercises
/// the exact same task-scoped helper as a worker, on a disposable project.
func checkMemberSpeech() async throws {
    let fm = FileManager.default
    let base = try makeDatabaseTestFolder().resolvingSymlinksInPath()
    defer { try? fm.removeItem(at: base) }
    let project = base.appendingPathComponent("test project")
    try fm.createDirectory(at: project, withIntermediateDirectories: false)
    let tool = base.appendingPathComponent("mock-cli")
    let script = #"""
#!/bin/bash
set -eu
exec 2>../diagnostic
trap 'echo "failed at line $LINENO" >&2' ERR
message=$(cat)
while [[ "$1" != "--output-last-message" ]]; do shift; done
reply="$2"
if [[ "$message" == *"本次权限为只读"* ]]; then
    test -z "${MYTEAM_SAY:-}"
    [[ "$message" != *"MYTEAM_SAY"* ]]
else
    test -x "$MYTEAM_SAY"
    [[ "$message" == *"$MYTEAM_SAY"* ]]
    "$HOME/.local/bin/codex" sandbox -c 'sandbox_mode="workspace-write"' -- /bin/bash -ec '
        if "$MYTEAM_SAY" -v "bad voice" -o rejected.wav "不应合成"; then exit 2; fi
        test ! -e rejected.wav
        "$MYTEAM_SAY" -v "Reed (Chinese (China mainland))" --file-format=WAVE --data-format=LEI16@22050 -r 215 -o "语音 1.wav" "三个 AI，同时开工！"
        "$MYTEAM_SAY" -v Tingting -o second.wav "怎么最忙的，还是你？"
        if "$MYTEAM_SAY" -o second.wav "不可覆盖"; then exit 3; fi
    '
fi
echo '{"type":"thread.started","thread_id":"ad258ad6-0e91-4155-92b8-c0daa7463cb6"}'
echo verified > "$reply"
"""#
    try script.write(to: tool, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
    let client = AgentClient(engine: .codex, executable: tool)
    let job = Assignment(role: Role.allCases.first(where: { $0 != .secretary })!, instruction: "合成旁白")
    for mode in [EmployeeAccess.readOnly, .workspaceWrite] {
        do {
            _ = try await client.run(job, directory: project.path, thread: nil, access: mode, timeout: .seconds(70))
        } catch {
            print(mode, (try? String(contentsOf: base.appendingPathComponent("diagnostic"), encoding: .utf8)) ?? "no diagnostics")
            exit(1)
        }
    }
    let files = try fm.contentsOfDirectory(atPath: project.path)
    precondition(Set(files) == ["语音 1.wav", "second.wav"])
    for name in files {
        let audio = try AVAudioFile(forReading: project.appendingPathComponent(name))
        precondition(audio.length > 4000 && audio.fileFormat.sampleRate == 22050)
        print("PASS:", name, audio.length, "frames")
    }
    print("PASS: read-only isolation, real sandbox WAV output, invalid voice, exclusive writes and cleanup")
}
