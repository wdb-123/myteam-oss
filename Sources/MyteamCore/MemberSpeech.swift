import Foundation
import Darwin
import AVFoundation

/// A single job's text-to-WAV channel. Only the employee chooses where to
/// move the result. Myteam never executes a project script or accepts paths.
final class MemberSpeech {
    struct Request: Decodable {
        let text: String
        let voice: String?
        let rate: Int?
        let take: Int?
    }
    private let directory: Int32
    private let root: URL
    private let token = "MyteamVoice-" + UUID().uuidString
    private var requests = 0
    let helper: URL?
    var input: String { "." + token + ".json" }
    var failure: String { "." + token + ".error" }

    init?(root: URL, temp: URL, runsCommands: Bool) {
        let fd = open(root.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        self.directory = fd
        self.root = root
        let script = temp.appendingPathComponent("myteam-say")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        if runsCommands, let config = try? encoder.encode([root.path, token]),
           FileManager.default.createFile(atPath: script.path,
             contents: Data(("#!/usr/bin/python3 -I\nroot, token = " + String(decoding: config, as: UTF8.self) + "\n" + Self.client).utf8),
             attributes: [.posixPermissions: 0o700]) {
            helper = script
        } else { helper = nil }
    }

    deinit { close(directory) }

    // Chat persists the format once. Only the guest needs a new request identifier.
    var chatInstructions: String {
        if let helper { return instructions.replacingOccurrences(of: helper.path, with: "$MYTEAM_SAY") }
        return instructions.replacingOccurrences(of: token, with: "<本轮配音编号>")
    }
    var chatID: String { helper == nil ? "本轮配音编号：" + token : "" }

    var instructions: String {
        let common = "【本轮本机配音】需要旁白时用 Myteam 的离线合成，默认普通话，仅输入朗读文本。每段最多 400 字，语速 90–360，限 80 段。逐段等待，校验后再混音。不要交付空音轨或让用户运行脚本。"
        if let helper {
            return common + " 用命令 \"\(helper.path)\" -v Reed -r 215 -o 旁白.wav '这里是解说'（环境变量 MYTEAM_SAY，兼容 say 的 22050Hz 单声道 WAV，支持 Reed、Tingting、Eddy、Samantha）。已有脚本的 /usr/bin/say 请改用此命令，保留沙箱。"
        }
        return common + " 在当前项目根目录写 \(input)，内容如 {\"text\":\"解说\",\"rate\":215,\"voice\":\"Reed\",\"take\":1}。等待同目录 \(token)-1.wav，失败看 \(failure)。换段递增 take，用同一请求文件，勿覆盖未处理请求。"
    }

    // The helper is run by the worker, with the worker's original sandbox.
    // It cannot supply a command, file to read or destination to the host.
    private static let client = #"""
import argparse, fcntl, json, os, pathlib, secrets, time
p = argparse.ArgumentParser()
p.add_argument('-v', default='Reed')
p.add_argument('-r', type=int, default=215)
p.add_argument('-o', type=pathlib.Path, required=True)
p.add_argument('--file-format', choices=['WAVE'])
p.add_argument('--data-format', choices=['LEI16@22050'])
p.add_argument('text')
a = p.parse_args()
if a.o.suffix.lower() != '.wav' or a.o.exists():
    p.error('请使用新的 WAV 文件名')
base = pathlib.Path(root)
req = base / ('.' + token + '.json')
error = base / ('.' + token + '.error')
with open(__file__, 'rb') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    take = secrets.randbelow(1000000000) + 1
    out = base / (token + '-' + str(take) + '.wav')
    tmp = req.with_suffix('.tmp')
    with tmp.open('x', encoding='utf8') as f:
        json.dump(dict(text=a.text, rate=a.r, voice=a.v, take=take), f, ensure_ascii=False)
    os.replace(tmp, req)
    for _ in range(650):
        if error.exists():
            msg = error.read_text()
            error.unlink()
            raise SystemExit(msg)
        if out.exists():
            with a.o.open('xb') as f:
                f.write(out.read_bytes())
            out.unlink()
            break
        time.sleep(.05)
    else:
        raise SystemExit('等待 Myteam 配音超时')
"""#

    func service(progress: (@Sendable ([AgentStep]) -> Void)?) async throws {
        var info = stat()
        guard fstatat(directory, input, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return }
        guard requests < 80 else { throw ClientError("本轮本机配音已达 80 段。") }
        requests += 1
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1, info.st_size <= 8192 else {
            throw ClientError("配音请求必须是 8 KB 以内的普通文件。")
        }
        let fd = openat(directory, input, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        var current = stat()
        guard fd >= 0 else { throw ClientError("无法打开本轮配音请求。") }
        defer { close(fd) }
        guard fstat(fd, &current) == 0, current.st_ino == info.st_ino, current.st_dev == info.st_dev,
              current.st_nlink == 1, (current.st_mode & S_IFMT) == S_IFREG,
              unlinkat(directory, input, 0) == 0 else { throw ClientError("配音请求已改变。") }
        do {
            let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: 8193) ?? Data()
            guard data.count <= 8192, let request = try? JSONDecoder().decode(Request.self, from: data),
                  (1...1_000_000_000).contains(request.take ?? 1) else { throw ClientError("请检查配音请求格式和段号。") }
            progress?([AgentStep(.tool, "本机合成旁白 · 第 \(requests) 段")])
            let wav = try await Self.render(request)
            try Task.checkCancellation()
            try publish(wav, as: "\(token)-\(request.take ?? 1).wav")
        } catch is CancellationError { throw CancellationError() }
        catch {
            let message = (error as? ClientError)?.errorDescription ?? "本机语音服务未完成合成。"
            try publish(Data(message.utf8), as: failure)
        }
    }

    private func publish(_ data: Data, as name: String) throws {
        var pinned = stat(), actual = stat()
        guard fstat(directory, &pinned) == 0, lstat(root.path, &actual) == 0,
              pinned.st_dev == actual.st_dev, pinned.st_ino == actual.st_ino else { throw ClientError("授权目录已变更。") }
        let tmp = ".myteam-" + UUID().uuidString
        let fd = openat(directory, tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ClientError("不能在当前项目生成配音。") }
        defer { close(fd); unlinkat(directory, tmp, 0) }
        try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: data)
        guard renameatx_np(directory, tmp, directory, name, UInt32(RENAME_EXCL)) == 0 else {
            throw ClientError("配音输出已存在或无法写入，请换段号。")
        }
    }

    static func render(_ request: Request) async throws -> Data {
        let rate = request.rate ?? 215
        let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (90...360).contains(rate), !text.isEmpty, text.count <= 400, text.utf8.count <= 4096,
              !text.contains("[["), !text.contains("]]"), !text.utf8.contains(0) else {
            throw ClientError("请提供 1–400 字纯文本和 90–360 的语速。")
        }
        let voice: String
        switch request.voice ?? "Reed" {
        case "Reed", "Reed (Chinese (China mainland))": voice = "Reed (Chinese (China mainland))"
        case "Eddy", "Eddy (Chinese (China mainland))": voice = "Eddy (Chinese (China mainland))"
        case "Tingting", "Samantha": voice = request.voice!
        default: throw ClientError("可选声音为 Reed、Eddy、Tingting、Samantha。")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("myteam-voice-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("voice.wav")
        let child = Process(), pipe = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        child.currentDirectoryURL = folder
        child.arguments = ["--file-format=WAVE", "--data-format=LEI16@22050", "-v", voice, "-r", String(rate), "-o", file.path]
        child.standardInput = pipe
        child.standardError = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        try pipe.fileHandleForWriting.write(contentsOf: Data((text + "\n").utf8))
        try pipe.fileHandleForWriting.close()
        let deadline = ContinuousClock.now + .seconds(25)
        while child.isRunning {
            guard ContinuousClock.now < deadline else { throw ClientError("本机配音超时，请缩短单段。") }
            try await Task.sleep(for: .milliseconds(40))
        }
        guard child.terminationStatus == 0, let audio = try? AVAudioFile(forReading: file),
              audio.fileFormat.sampleRate == 22050, audio.fileFormat.channelCount == 1,
              audio.length > 0, audio.length <= 22050 * 180,
              let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)) else {
            throw ClientError("本机语音服务未返回声音，请检查中文系统声音。")
        }
        try audio.read(into: buffer)
        guard let samples = buffer.floatChannelData?[0],
              UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)).contains(where: { abs($0) > 0.005 }) else {
            throw ClientError("合成结果为静音，未交付。")
        }
        return try Data(contentsOf: file)
    }
}
