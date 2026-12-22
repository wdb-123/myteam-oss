import Foundation

/// The pinned SAU release calls Patchright with a path. Adapt only that child's
/// state boundary to dictionaries. Its existence check sees an empty marker.
/// No session data is passed via argv, environment variables or a JSON file.
enum ChannelSession {
    static let script = #"""
    import asyncio, json, os, sys, tempfile
    from pathlib import Path
    os.umask(0o077)
    result = os.fdopen(os.dup(1), 'wb')
    os.dup2(2, 1)
    session = json.load(sys.stdin.buffer)
    sys.path.insert(0, os.getcwd())
    from patchright.async_api import Browser, BrowserContext, async_playwright
    # Disable SAU file logging before any session is given to an uploader.
    import conf
    with tempfile.TemporaryDirectory(prefix='myteam-log-') as logs:
        base, conf.BASE_DIR = conf.BASE_DIR, Path(logs)
        from utils.log import logger
        logger.remove()
        conf.BASE_DIR = base
    import sau_cli
    import sau_commands.arguments as paths
    original_open, original_state = Browser.new_context, BrowserContext.storage_state

    async def run(root):
        global session
        paths.BASE_DIR = root
        if sys.argv[1] == 'open-note':
            async with async_playwright() as p:
                browser = await p.chromium.launch(headless=False, channel='chromium')
                ctx = await browser.new_context(storage_state=session)
                page = await ctx.new_page()
                await page.goto('https://creator.xiaohongshu.com/', wait_until='domcontentloaded')
                await page.wait_for_event('close', timeout=0)
            return
        args = sau_cli.build_parser().parse_args(sys.argv[1:])
        if args.platform not in ('xiaohongshu', 'tencent') or args.action not in ('login','check','upload-video'):
            raise SystemExit(10)
        if args.action == 'upload-video' and not (args.platform == 'tencent' and args.draft):
            raise SystemExit(10)
        marker = paths.resolve_account_file(args.platform, args.account)
        if session is not None:
            marker.touch(mode=0o600)
        async def open_context(self, *a, **kw):
            state = kw.get('storage_state')
            if state is not None:
                if Path(state) != marker or not session:
                    raise RuntimeError('session')
                kw['storage_state'] = session
            return await original_open(self, *a, **kw)
        async def capture(self, *a, **kw):
            global session
            dest = kw.pop('path', None)
            if a or (dest is not None and Path(dest) != marker):
                raise RuntimeError('session')
            value = await original_state(self, **kw)
            if dest is not None:
                session = value
                marker.touch(mode=0o600)
            return value
        Browser.new_context = open_context
        BrowserContext.storage_state = capture
        if await sau_cli.dispatch(args) != 0 or not session or marker.stat().st_size:
            raise SystemExit(11)
        if args.action != 'check':
            result.write(json.dumps(session, separators=(',',':')).encode())
            result.flush()
    with tempfile.TemporaryDirectory(prefix='myteam-sau-') as folder:
        asyncio.run(run(Path(folder).resolve()))
    """#

    static func valid(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count < 4_194_304,
              let object = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let cookies = object["cookies"] as? [[String:Any]], !cookies.isEmpty,
              object["origins"] is [Any] else { return false }
        return true
    }

    static func run(_ args: [String], state: Data?, timeout: Int) async throws -> Data {
        let process = Process(), input = Pipe(), output = Pipe()
        let root = SocialUpload.root
        process.executableURL = root.appendingPathComponent("venv/bin/python")
        process.currentDirectoryURL = root.appendingPathComponent("source")
        process.arguments = ["-I","-c",script] + args
        process.environment = ["HOME":FileManager.default.homeDirectoryForCurrentUser.path,
                               "PATH":"/usr/bin:/bin:/usr/sbin:/sbin", "LANG":"en_US.UTF-8",
                               "PLAYWRIGHT_BROWSERS_PATH":root.appendingPathComponent("browser").path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        var detached = false
        defer { if !detached && process.isRunning { process.terminate() } }
        let reader = Task.detached { try output.fileHandleForReading.readToEnd() ?? Data() }
        try input.fileHandleForWriting.write(contentsOf:state ?? Data("null".utf8))
        try input.fileHandleForWriting.close()
        for n in 0..<(timeout * 4) {
            try Task.checkCancellation()
            if !process.isRunning {
                guard process.terminationStatus == 0 else {
                    throw ClientError(args.contains("check") ? "会话校验未通过，请检查网络或重新扫码。" : "平台操作中止，请检查浏览器和账号状态。")
                }
                return try await reader.value
            }
            if args.first == "open-note" && n == 5 {
                detached = true
                return Data()
            }
            try await Task.sleep(for:.milliseconds(250))
        }
        throw ClientError("等待平台超时，请核对后台状态。")
    }
}
