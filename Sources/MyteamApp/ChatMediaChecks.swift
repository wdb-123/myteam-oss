import AppKit
import MyteamCore
import UniformTypeIdentifiers

@MainActor func verifyChatMedia(in directory: URL) async {
    let mixed = """
    已生成 [视频](<输出/演示 1.MOV>)，另附 `输出/动画.gif`。
    ![封面](输出/封面.png)

    输出/样片.mp4

    [重复](输出/封面.png) [远程](https://example.com/private.mp4)

    ```text
    示例.mp4
    ```
    """
    let links = ReplyDocument.parse(mixed).blocks.compactMap { block -> String? in
        if case let .media(url, _) = block.content { return url.lastPathComponent }
        return nil
    }
    precondition(links == ["演示 1.MOV", "动画.gif", "封面.png", "样片.mp4"], "media order: \(links)")
    let outside = Portrait.resources.url(forResource: "work-0", withExtension: "gif", subdirectory: "Motion")!
    let shortcut = directory.appendingPathComponent("shortcut.mp4")
    try! FileManager.default.createSymbolicLink(at: shortcut, withDestinationURL: outside)
    precondition(ProjectLocalFile.resolve(shortcut, in: directory.path) == nil)
    precondition(ProjectLocalFile.resolve(outside, in: directory.path) == nil)
    precondition(ProjectLocalFile.resolve(URL(string: "https://example.com/clip.mp4")!, in: directory.path) == nil)
    precondition((try? ChatFile(name: "fake.mp4", data: Data("just text".utf8))) == nil)
    let data = try! Data(contentsOf: outside)
    let dbURL = directory.appendingPathComponent("media.sqlite3")
    let store = DemoStore(storage: dbURL)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setData(data, forType: .init(UTType.gif.identifier))
    precondition(store.receive(board) && store.attachments.first?.motion == .gif)
    let file = directory.appendingPathComponent("动图.gif")
    try! data.write(to: file)
    precondition(ReplyPicture.load(file, directory: directory.path)?.animation == data)
    let fixture = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("宣传片/Myteam-30秒宣传片.mp4")
    if FileManager.default.fileExists(atPath: fixture.path) {
        let clip = try! ChatFile(url: fixture)
        store.attach([clip])
        precondition(store.attachments.last?.video == true)
    }
    await store.waitForSaves()
    let restored = DemoStore(storage: dbURL)
    precondition(restored.attachments == store.attachments)
    for ref in restored.attachments {
        let original = try! restored.attachedFile(ref)
        let png = try! await original.modelImage()
        precondition(png?.starts(with: [137, 80, 78, 71]) == true)
        if ref.video {
            let movie = try! await ReplyMovie.Source.attachment(ref, restored).load()
            let cover = try! await movie.cover(maxPixels: 240)
            precondition(cover.seconds > 0 && cover.image.width <= 240)
            precondition((try? Data(contentsOf: movie.url)) == (try? Data(contentsOf: fixture)))
        } else {
            let thumbnail = await ReplyPicture.Source.attachment(ref, restored).load(maxPixels: 80)
            precondition(thumbnail?.animation == data && original.imageData == data)
            let preview = await ReplyPicture.Source.attachment(ref, restored).load(maxPixels: 720)
            precondition(preview != nil && ReplyPicture.thumbnail(ref, restored)?.preview === preview?.preview)
            precondition(ReplyPicture.thumbnail(ref, store) == nil, "Preview caches are isolated by store")
        }
    }
    print("PASS: local agent media, GIF clipboard, original bytes, model stills, reopened attachments", restored.attachments.count)
}
