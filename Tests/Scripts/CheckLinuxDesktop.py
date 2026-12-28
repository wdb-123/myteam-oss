"""Offline exercises for the Linux package. No desktop, network, or real account needed."""
import base64
import contextlib
import hashlib
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
from unittest.mock import Mock, patch

folder = Path(__file__).resolve().parents[2] / "Sources/MyteamApp/Resources/LinuxDesktop"
common = (folder / "session.py").read_text() + "\n"
pkg = (common + (folder / "host.py").read_text()).encode()
digest = hashlib.sha256(pkg).hexdigest()
setup = {"__name__": "installer"}
host = {"__name__": "host"}
exec(common + (folder / "setup.py").read_text(), setup)
exec(pkg, host)
props = dict(Active="yes", Remote="no", LockedHint="no", User=str(os.getuid()), Type="x11")
assert host["available"](props)
for field, value in [("Type", "wayland"), ("LockedHint", "yes"), ("Remote", "yes"), ("Active", "no"), ("User", "999999")]:
    assert not host["available"]({**props, field: value})
for code, text, expected in [(1, "", None), (5, "", None), (0, "", "view"), (1, "control\n", "control")]:
    with patch.object(subprocess, "run", return_value=SimpleNamespace(stdout=text, returncode=code)):
        assert host["consent"]("Example", "?", "view", "control") == expected
print("PASS: active local X11 only, refuse/timeout/view/control consent")

with tempfile.TemporaryDirectory() as work:
    root = Path(work).resolve()
    target = root / "myteam/host.py"
    setup.update(TARGET=target, desktop=lambda: ("1", "OK"), session_props=lambda _: props, reserve=lambda: None)
    setup["consent"] = lambda *args: None
    real_is_file = Path.is_file
    with patch.object(Path, "is_file", lambda p: str(p) == "/usr/bin/ffmpeg" or real_is_file(p)):
        assert setup["prepare"]("check", digest) == "MISSING"
        with contextlib.redirect_stdout(io.StringIO()) as out:
            assert setup["prepare"]("install", digest) == "DENIED"
        assert out.getvalue() == "" and not target.exists()
        setup["consent"] = lambda *args: "OK"
        with patch.object(sys, "stdin", SimpleNamespace(buffer=io.BytesIO(pkg))), contextlib.redirect_stdout(io.StringIO()) as out:
            assert setup["prepare"]("install", digest) == "INSTALLED"
        assert out.getvalue() == "MYTEAM-SEND\n" and target.read_bytes() == pkg
        assert target.stat().st_mode & 0o077 == 0
        assert setup["prepare"]("install", digest) == "READY"
        assert setup["install"](target, digest, io.BytesIO(pkg[:-1])) == "BADHASH"
        assert target.read_bytes() == pkg
        foreign = root / "foreign"
        foreign.write_bytes(b"private")
        assert setup["install"](foreign, digest, io.BytesIO(pkg)) == "UNSAFE"
        link = root / "symlink"
        link.symlink_to(foreign)
        assert setup["install"](link, digest, io.BytesIO(pkg)) == "UNSAFE"
        assert foreign.read_bytes() == b"private"
print("PASS: install only after acceptance, checksum, no duplicate writes or replacing unrelated files")

host.update(desktop=lambda: ("1", "OK"), reserve=lambda: None, session_props=lambda _: props)
for answer, permitted in [(None, None), ("仅查看", False), ("共享并允许键鼠操作", True)]:
    screen, stream = Mock(), Mock()
    host.update(Screen=lambda: screen, consent=lambda *args: answer, share=stream)
    with patch.object(os, "write") as write:
        host["main"]()
        if permitted is None:
            write.assert_called_once_with(1, b"DENY")
            stream.assert_not_called()
        else:
            stream.assert_called_once_with("1", screen, permitted)
with patch.object(subprocess, "run", side_effect=[SimpleNamespace(returncode=1), SimpleNamespace(returncode=0)]):
    opts, gpu = host["encoder"]()
    assert not gpu and "libx264" in opts
print("PASS: separate sharing permission, NVENC fallback to software H.264")

host["__file__"] = str(target)
for reply, ready in [(b"READY\n", True), (b"", False), (None, False)]:
    child, fallback = Mock(), Mock()
    child.poll.return_value = None
    child.stdout.readline.return_value = reply
    with patch.object(host["select"], "select", return_value=([child.stdout] if reply is not None else [], [], [])), \
            patch.object(subprocess, "Popen", side_effect=[child, fallback]) as launch:
        result = host["sharing_indicator"]("仅查看")
        assert "--indicator" in launch.call_args_list[0].args[0]
        if ready:
            assert result is child and launch.call_count == 1
            child.terminate.assert_not_called()
        else:
            assert result is fallback and launch.call_args.args[0][0] == "zenity"
            child.terminate.assert_called_once()
print("PASS: use tray when registered, retain a stop action on missing tray or timeout")

with tempfile.TemporaryDirectory() as temp:
    path = Path(temp) / "host.py"
    path.write_bytes(pkg)
    host["__file__"] = str(path)
    device = "b" * 64
    marker = host["grant_path"](device)
    launch = 'exec /usr/bin/python3 -I "$HOME/.local/share/myteam-desktop/host.py" --myteam-share'
    def check(expected):
        with contextlib.redirect_stdout(io.StringIO()) as status:
            host["paired_request"](device, "myteam-check " + digest)
        assert status.getvalue().strip() == "MYTEAM-" + expected
    check("REVOKED")
    marker.touch(mode=0o600)
    check("PAIRED")
    assert not host["granted"]("c" * 64)
    try:
        host["paired_request"](device, "echo test; " + launch)
        raise AssertionError("arbitrary command accepted")
    except SystemExit as e:
        assert e.code == 1
    screen, stream, prompt = Mock(), Mock(), Mock()
    host.update(Screen=lambda: screen, share=stream, consent=prompt)
    host["paired_request"](device, launch)
    stream.assert_called_once_with("1", screen, True, device)
    prompt.assert_not_called()
    def thumb():
        with contextlib.redirect_stdout(io.StringIO()) as out:
            host["paired_request"](device, "myteam-thumb")
        return out.getvalue().split()
    os.environ.setdefault("DISPLAY", ":0")
    jpeg = b"\xff\xd8\xff\xe0frame"
    with patch.object(subprocess, "run", return_value=SimpleNamespace(stdout=jpeg, returncode=0)) as grab:
        assert thumb() == ["MYTEAM-THUMB", base64.b64encode(jpeg).decode()]
        args = grab.call_args.args[0]
        assert args[0] == "/usr/bin/ffmpeg" and "x11grab" in args and args[args.index("-frames:v") + 1] == "1"
    for stdout, code in [(b"not a jpeg", 0), (jpeg, 1)]:
        with patch.object(subprocess, "run", return_value=SimpleNamespace(stdout=stdout, returncode=code)):
            assert thumb() == ["MYTEAM-OFFLINE"]
    prompt.assert_not_called()
    host["desktop"] = lambda: (None, "NOSESSION")
    check("NOSESSION")
    assert thumb() == ["MYTEAM-NOSESSION"]
    with patch.object(os, "write") as write:
        host["paired_request"](device, launch)
        write.assert_called_once_with(1, b"OFFL")
    marker.unlink()
    check("REVOKED")
    assert thumb() == ["MYTEAM-REVOKED"]
    with patch.object(os, "write") as write:
        host["paired_request"](device, launch)
        write.assert_called_once_with(1, b"DENY")
    assert stream.call_count == 1
print("PASS: paired device only, reject shell requests, locked desktop and revoked pairing, card thumbnails")
