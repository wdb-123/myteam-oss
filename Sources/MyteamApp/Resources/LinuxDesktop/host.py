"""Visible, one-session X11 sharing. No listener or background service."""
import base64
import ctypes as c
import hashlib
import select
import struct
import sys
import time


class Screen:
    def __init__(self):
        self.keys, self.buttons = set(), 0
        self.x = c.CDLL("libX11.so.6")
        self.x.XOpenDisplay.restype = c.c_void_p
        self.display = c.c_void_p(self.x.XOpenDisplay(None))
        if not self.display.value:
            raise ValueError()
        index = self.x.XDefaultScreen(self.display)
        self.width = self.x.XDisplayWidth(self.display, index)
        self.height = self.x.XDisplayHeight(self.display, index)
        if not (0 < self.width <= 8192 and 0 < self.height <= 8192 and
                self.width * self.height <= 16777216 and self.width % 2 == self.height % 2 == 0):
            raise ValueError()
        try:
            self.xt = c.CDLL("libXtst.so.6")
        except OSError:
            self.xt = None

    def key(self, symbol, down):
        code = self.x.XKeysymToKeycode(self.display, c.c_ulong(symbol)) & 255
        if code and (down or code in self.keys):
            self.xt.XTestFakeKeyEvent(self.display, code, int(down), c.c_ulong(0))
            (self.keys.add if down else self.keys.discard)(code)

    def mouse(self, mask):
        for i in range(5):
            bit = 1 << i
            if (mask ^ self.buttons) & bit:
                self.xt.XTestFakeButtonEvent(self.display, i + 1, int(bool(mask & bit)), c.c_ulong(0))
        self.buttons = mask

    def apply(self, data):
        while data:
            if data[0] not in (4, 5):
                raise ValueError()
            size = 8 if data[0] == 4 else 6
            if len(data) < size:
                break
            if size == 8:
                self.key(int.from_bytes(data[4:8], "big"), bool(data[1]))
            else:
                mask, x, y = struct.unpack(">BHH", data[1:6])
                if x < self.width and y < self.height:
                    self.xt.XTestFakeMotionEvent(self.display, -1, x, y, c.c_ulong(0))
                    self.mouse(mask)
            del data[:size]
        self.x.XFlush(self.display)

    def close(self):
        self.mouse(0)
        for code in self.keys:
            self.xt.XTestFakeKeyEvent(self.display, code, 0, c.c_ulong(0))
        self.x.XCloseDisplay(self.display)


def encoder():
    gpu = ["-c:v", "h264_nvenc", "-preset", "p1", "-tune", "ull", "-zerolatency", "1"]
    cpu = ["-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency", "-threads", "4"]
    for options in (gpu, cpu):
        probe = ["/usr/bin/ffmpeg", "-nostdin", "-loglevel", "error", "-f", "lavfi",
                 "-i", "color=s=320x240", "-frames:v", "1"] + options + ["-f", "null", "-"]
        if sp.run(probe, stdin=sp.DEVNULL, stdout=sp.DEVNULL, stderr=sp.DEVNULL, timeout=6).returncode == 0:
            return options, options == gpu
    raise ValueError()


def stop(proc):
    if proc and proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=2)
        except sp.TimeoutExpired:
            proc.kill()
            proc.wait()


def grant_path(device):
    if not re.fullmatch(r"[0-9a-f]{64}", device):
        raise ValueError()
    return Path(__file__).resolve().parent / ("paired-" + device)


def granted(device):
    path = grant_path(device)
    return (not path.is_symlink() and path.is_file() and path.stat().st_uid == os.getuid()
            and not path.stat().st_mode & 0o077 and path.stat().st_size == 0)


def tray(label, device=""):
    """A separate GTK process keeps the stop action independent of encoding."""
    import gi
    gi.require_version("Gtk", "3.0")
    from gi.repository import GLib, Gtk

    if not Gtk.init_check()[0]:
        return
    # Ubuntu provides the library without the optional AppIndicator GI bindings.
    lib = c.CDLL("libayatana-appindicator3.so.1")
    lib.app_indicator_new.restype = c.c_void_p
    item = c.c_void_p(lib.app_indicator_new(b"myteam-desktop", b"video-display", 0))
    if not item.value:
        return
    menu = Gtk.Menu()
    details = Gtk.MenuItem(label="Myteam 正在共享桌面 · " + label)
    details.set_sensitive(False)
    end = Gtk.MenuItem(label="停止共享")
    end.connect("activate", lambda *_: Gtk.main_quit())
    menu.append(details)
    menu.append(end)
    if device:
        def revoke(*_):
            try:
                grant_path(device).unlink()
            finally:
                Gtk.main_quit()
        forget = Gtk.MenuItem(label="断开并撤销这台 Mac 的直连")
        forget.connect("activate", revoke)
        menu.append(forget)
    menu.show_all()
    pointer = c.pythonapi.PyCapsule_GetPointer
    pointer.restype = c.c_void_p
    pointer.argtypes = [c.py_object, c.c_char_p]
    lib.app_indicator_set_menu(item, c.c_void_p(pointer(menu.__gpointer__, None)))
    lib.app_indicator_set_title(item, b"Myteam")
    lib.app_indicator_set_label(item, "共享中".encode(), b"")

    @c.CFUNCTYPE(None, c.c_void_p, c.c_int, c.c_void_p)
    def connection_changed(_, connected, data):
        if connected:
            print("READY", flush=True)
        else:
            Gtk.main_quit()

    lib.g_signal_connect_data(item, b"connection-changed", connection_changed, None, None, 0)
    lib.app_indicator_set_status(item, 1)
    GLib.io_add_watch(0, GLib.IO_HUP | GLib.IO_ERR, lambda *_: Gtk.main_quit())
    Gtk.main()


def sharing_indicator(label, device=""):
    child = sp.Popen([sys.executable, "-I", __file__, "--indicator", label, device],
                     stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.DEVNULL)
    try:
        if select.select([child.stdout], [], [], 3)[0] and child.stdout.readline() == b"READY\n":
            return child
    except OSError:
        stop(child)
        raise
    stop(child)
    return sp.Popen(["zenity", "--progress", "--pulsate", "--title=Myteam · 正在共享桌面",
                     "--text=正在通过 SSH 共享整个桌面 · " + label,
                     "--cancel-label=停止共享"], stdin=sp.PIPE, stdout=sp.DEVNULL, stderr=sp.DEVNULL)


def share(sid, screen, control, device=""):
    indicator = video = None
    try:
        label = "允许查看和键鼠操作" if control else "仅查看"
        if device:
            label = "已配对的 Mac · " + label
        indicator = sharing_indicator(label, device)
        options, gpu = encoder()
        if indicator.poll() is not None or not available(session_props(sid)) or (device and not granted(device)):
            return
        rate = "60" if gpu else "30"
        args = ["/usr/bin/ffmpeg", "-nostdin", "-loglevel", "error", "-f", "x11grab",
                "-draw_mouse", "1", "-framerate", rate, "-video_size", f"{screen.width}x{screen.height}",
                "-i", os.environ["DISPLAY"], "-an", "-pix_fmt", "yuv420p"] + options + [
                "-b:v", "12M", "-maxrate", "16M", "-bufsize", "2M", "-g", rate, "-bf", "0",
                "-flush_packets", "1", "-flvflags", "no_duration_filesize", "-f", "flv", "pipe:1"]
        os.write(1, struct.pack(">4sHHBB", b"MTL1", screen.width, screen.height, int(control), int(gpu)))
        video = sp.Popen(args, stdin=sp.DEVNULL, stderr=sp.DEVNULL)
        data = bytearray()
        next_check = time.monotonic() + 1
        while indicator.poll() is None and video.poll() is None:
            if time.monotonic() >= next_check:
                if not available(session_props(sid)) or (device and not granted(device)):
                    break
                next_check = time.monotonic() + 1
            if select.select([0], [], [], 0.1)[0]:
                chunk = os.read(0, 4096)
                if not chunk or not control:
                    break
                data.extend(chunk)
                screen.apply(data)
    finally:
        stop(video)
        stop(indicator)
        screen.close()


def thumbnail(device):
    # One small JPEG of the unlocked desktop for the paired Mac's card. No consent dialog, no indicator.
    if not granted(device):
        print("MYTEAM-REVOKED")
        return
    sid, reason = desktop()
    if not sid:
        print("MYTEAM-" + reason)
        return
    shot = sp.run(["/usr/bin/ffmpeg", "-nostdin", "-loglevel", "error", "-f", "x11grab", "-draw_mouse", "0",
                   "-i", os.environ["DISPLAY"], "-frames:v", "1", "-vf", "scale=480:-2", "-q:v", "8",
                   "-f", "mjpeg", "pipe:1"], stdin=sp.DEVNULL, stdout=sp.PIPE, stderr=sp.DEVNULL, timeout=8)
    if shot.returncode or not shot.stdout.startswith(b"\xff\xd8\xff") or len(shot.stdout) > 400000:
        print("MYTEAM-OFFLINE")
        return
    print("MYTEAM-THUMB")
    print(base64.b64encode(shot.stdout).decode())


def paired_request(device, command):
    # OpenSSH supplies the device ID in a fixed forced command. Never evaluate client input.
    if command == "uname -s":
        print("Linux")
    elif command.startswith("myteam-check "):
        if not granted(device):
            print("MYTEAM-REVOKED")
        elif command != "myteam-check " + hashlib.sha256(Path(__file__).read_bytes()).hexdigest():
            print("MYTEAM-RESTRICTED")
        else:
            sid, reason = desktop()
            print("MYTEAM-" + ("PAIRED" if sid else reason))
    elif command == "myteam-thumb":
        thumbnail(device)
    elif command == 'exec /usr/bin/python3 -I "$HOME/.local/share/myteam-desktop/host.py" --myteam-share':
        if not granted(device):
            os.write(1, b"DENY")
            return
        main(device)
    else:
        raise SystemExit(1)


def main(device=""):
    sid, _ = desktop()
    if not sid:
        os.write(1, b"OFFL")
        return
    lease = reserve()
    screen = Screen()
    if device:
        if not granted(device) or not available(session_props(sid)):
            screen.close()
            os.write(1, b"DENY")
            return
        share(sid, screen, bool(screen.xt), device)
        return
    allow = "共享并允许键鼠操作"
    choice = consent("请求共享当前桌面", "已登录本账户的 Myteam 客户端请求查看整个桌面。"
                     "\n请先关闭敏感内容。可从顶栏「共享中」或共享窗口停止共享。",
                     "仅查看", allow if screen.xt else None)
    if choice is None or not available(session_props(sid)):
        os.write(1, b"DENY")
        screen.close()
        return
    share(sid, screen, choice == allow)


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "--indicator":
        tray(sys.argv[2], sys.argv[3])
        sys.exit(0)
    try:
        if len(sys.argv) == 3 and sys.argv[1] == "--paired":
            paired_request(sys.argv[2], os.environ.get("SSH_ORIGINAL_COMMAND", ""))
        else:
            main()
    except (OSError, ValueError, sp.SubprocessError):
        try:
            os.write(1, b"FAIL")
        except OSError:
            pass
        sys.exit(1)
