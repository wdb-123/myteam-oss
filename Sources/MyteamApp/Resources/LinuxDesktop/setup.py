"""Only the confirmation and readiness check run before the package is requested."""
import hashlib
import sys
import tempfile
import time

TARGET = Path.home() / ".local/share/myteam-desktop/host.py"


def install(path, digest, incoming):
    content = incoming.read(256 * 1024 + 1)
    if not content or len(content) > 256 * 1024 or hashlib.sha256(content).hexdigest() != digest:
        return "BADHASH"
    if path.resolve() != path or path.is_symlink():
        return "UNSAFE"
    if path.exists() and (not path.is_file() or path.stat().st_size > 262144):
        return "UNSAFE"
    if path.exists() and not path.read_bytes().startswith(b'"""Shared checks for the foreground Linux desktop.'):
        return "UNSAFE"
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temp:
        try:
            temp.write(content)
            temp.flush()
            os.fsync(temp.fileno())
            os.replace(temp.name, path)
        finally:
            if os.path.exists(temp.name):
                os.unlink(temp.name)
    return "INSTALLED"


def prepare(action, digest):
    sid, reason = desktop()
    if not sid:
        return reason
    installed = TARGET.is_file() and not TARGET.is_symlink() and TARGET.stat().st_size <= 262144 and (
        hashlib.sha256(TARGET.read_bytes()).hexdigest() == digest)
    ffmpeg = Path("/usr/bin/ffmpeg").is_file()
    if installed and ffmpeg:
        return "READY"
    if not ffmpeg and not Path("/usr/bin/apturl").is_file():
        return "NOFFMPEG"
    if action != "install":
        return "MISSING" if ffmpeg else "APT"
    lease = reserve()
    explanation = ("已登录此账户的 Myteam 客户端请求安装或更新 Linux 桌面共享组件。"
                   "\n位置 ~/.local/share/myteam-desktop/host.py\n不会开机自启或监听网络端口。"
                   "\n每次共享屏幕及允许键鼠操作都需在本机确认。")
    if not ffmpeg:
        explanation += "\n还需安装 FFmpeg。将打开 Ubuntu 软件安装器，请在本机确认。"

    if not consent("安装桌面共享组件", explanation, "同意安装") or not available(session_props(sid)):
        return "DENIED"
    if not ffmpeg:
        # Only the local software installer can confirm and authorize system changes.
        installer = sp.Popen(["/usr/bin/apturl", "apt:ffmpeg"], stdin=sp.DEVNULL,
                             stdout=sp.DEVNULL, stderr=sp.DEVNULL)
        for _ in range(120):
            if installer.poll() is not None:
                break
            time.sleep(1)
        if not Path("/usr/bin/ffmpeg").is_file() or not available(session_props(sid)):
            return "NOFFMPEG"
    print("MYTEAM-SEND", flush=True)
    return install(TARGET, digest, sys.stdin.buffer)


if __name__ == "__main__":
    try:
        print("MYTEAM-" + prepare(*sys.argv[1:]), flush=True)
    except (OSError, ValueError, sp.SubprocessError):
        print("MYTEAM-FAILED", flush=True)
