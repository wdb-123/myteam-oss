"""Shared checks for the foreground Linux desktop. Invoked using python3 -I."""
import os
import fcntl
import re
import subprocess as sp
from pathlib import Path

os.environ["PATH"] = "/usr/bin:/bin"


def output(*args):
    return sp.check_output(args, stdin=sp.DEVNULL, stderr=sp.DEVNULL, timeout=4, text=True).strip()


def session_props(sid):
    return dict(row.split("=", 1) for row in output(
        "loginctl", "show-session", sid, "-p", "User", "-p", "Active", "-p", "Remote",
        "-p", "Type", "-p", "Display", "-p", "LockedHint").splitlines() if "=" in row)


def available(props):
    return (props.get("User") == str(os.getuid()) and props.get("Active") == "yes"
            and props.get("Remote") == "no" and props.get("LockedHint") == "no"
            and props.get("Type") == "x11")


def desktop():
    uid = str(os.getuid())
    if uid == "0":
        return None, "ROOT"
    sid = output("loginctl", "show-user", uid, "-p", "Display", "--value")
    if not re.fullmatch(r"[a-zA-Z0-9]+", sid):
        return None, "NOSESSION"
    props = session_props(sid)
    if props.get("Type") == "wayland":
        return None, "WAYLAND"
    if not available(props):
        return None, "NOSESSION"
    display = props.get("Display", "")
    os.environ["XDG_RUNTIME_DIR"] = "/run/user/" + uid
    os.environ["DBUS_SESSION_BUS_ADDRESS"] = "unix:path=/run/user/" + uid + "/bus"
    os.environ.pop("XAUTHORITY", None)
    try:
        for entry in output("systemctl", "--user", "show-environment").splitlines():
            k, _, value = entry.partition("=")
            if k == "XAUTHORITY" and os.path.isabs(value):
                os.environ[k] = value
            if k == "DISPLAY" and not display:
                display = value
    except (OSError, sp.SubprocessError):
        pass
    if not re.fullmatch(r":[0-9]+(\.[0-9]+)?", display):
        return None, "NOSESSION"
    os.environ.update(DISPLAY=display, GDK_BACKEND="x11")
    if not Path("/usr/bin/zenity").is_file():
        return None, "NODIALOG"
    return sid, "OK"


def reserve():
    # Do not present another consent dialog while this client can send input.
    lease = open(Path(os.environ["XDG_RUNTIME_DIR"]) / "myteam-desktop.lock", "a", encoding="utf8")
    fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
    return lease


def consent(title, text, accept, extra=None):
    source = os.environ.get("SSH_CONNECTION", "").split()
    if source and re.fullmatch(r"[0-9a-fA-F.:]+", source[0]):
        text += "\n请求来源 " + source[0]
    args = ["zenity", "--question", "--no-markup", "--default-cancel", "--timeout=45",
            "--title=Myteam · " + title, "--text=" + text, "--ok-label=" + accept, "--cancel-label=拒绝"]
    if extra:
        args.append("--extra-button=" + extra)
    result = sp.run(args, stdin=sp.DEVNULL, stdout=sp.PIPE, stderr=sp.DEVNULL, timeout=50, text=True)
    if extra and result.stdout.strip() == extra:
        return extra
    return accept if result.returncode == 0 else None
