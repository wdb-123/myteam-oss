"""Cage stdio MCP. Only signed wake-up notices ever enter the shared checkout."""
import contextlib
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import select
import socket
import stat
import struct
import subprocess
import sys

TOOLS = {"myteam_recall", "myteam_conversation", "myteam_remember"}
SSH = "myteam_ssh"
HERE = Path(__file__).resolve().parent
BOX = ".myteam-cage-requests"
LIMIT = 262144


def encode(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode() + b"\n"


def failure(i):
    return {"jsonrpc": "2.0", "id": i, "error": {"code": -32603,
            "message": "Myteam 记忆连接不可用，请确认 Cage 正在运行、项目已共享且本机服务可用。"}}


def signature(key, nonce):
    return hmac.digest(key, nonce.encode(), "sha256").hex()


def invoke(message, config):
    """Never accept an executable, database, working directory or MCP server from Cage."""
    method = message["method"]
    request = {"jsonrpc": "2.0", "id": message["id"], "method": method}
    if method == "initialize":
        request["params"] = {"protocolVersion": message.get("params", {}).get("protocolVersion", "")}
    elif method == "tools/call":
        params = message["params"]
        args = params.get("arguments", {})
        project = config["project"]
        if (params["name"] not in TOOLS | {SSH} or not isinstance(args, dict)
                or args.get("project", project) != project):
            raise ValueError("scope")
        request["params"] = {"name": params["name"], "arguments":
                             args if params["name"] == SSH else {**args, "project": project}}
    elif method not in ("tools/list", "ping"):
        return {"jsonrpc": "2.0", "id": message["id"], "error": {"code": -32601, "message": "Method not found"}}
    binary = Path(config["program"])
    if binary.is_symlink() or binary.resolve() != binary or Path(config["project"]).resolve() != Path(config["project"]):
        raise ValueError("invalid local path")
    args = [str(binary), "--tool", "claude", "--database", config["database"]]
    if config.get("guest"):
        args += ["--ssh-project", config["project"]]
    if "home" in config:
        args += ["--home", config["home"]]
    env = {"HOME": str(Path.home()), "PATH": "/usr/bin:/bin"}
    # Only the Mac-side SSH client uses the login agent. Never forward its socket to the guest.
    if method == "tools/call" and params["name"] == SSH and os.environ.get("SSH_AUTH_SOCK"):
        env["SSH_AUTH_SOCK"] = os.environ["SSH_AUTH_SOCK"]
    result = subprocess.run(args, input=encode(request), stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, timeout=72, check=True,
                            cwd=HERE, env=env)
    reply = json.loads(result.stdout)
    if method == "initialize":
        reply["result"]["instructions"] += "\n已绑定当前 Myteam 项目，无需填 project。需要接续任务时先查记忆，完成后写回进度。"
    if method == "tools/list":
        result = reply["result"]
        result["tools"] = [t for t in result["tools"] if t["name"] in TOOLS | {SSH}]
        for tool in result["tools"]:
            if tool["name"] == "myteam_conversation":
                tool["description"] = "按时间读取当前项目的 Myteam 员工对话和已迁入的工作记录。用 query 筛选或指定 member。"
            schema = tool["inputSchema"]
            schema["properties"].pop("project", None)
            schema["required"] = [k for k in schema["required"] if k != "project"]
    return reply


# Fixed guest helper. It can only reach a one-shot local socket of this user.
RELAY = r"""
import socket,sys
with socket.socket(socket.AF_UNIX) as s:
    s.settimeout(82)
    s.connect('\0myteam-' + sys.argv[1])
    with s.makefile('rb') as f:
        print(f.readline(262145).decode().rstrip(), flush=True)
    s.sendall(sys.stdin.buffer.readline(1048576))
"""


def serve_one(nonce, config):
    command = [config["cage"], "run", "--workdir", config["project"],
               "/usr/bin/python3", "-I", "-c", RELAY, nonce]
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, cwd=HERE) as p:
        try:
            if not select.select([p.stdout], [], [], 9)[0]:
                raise TimeoutError()
            line = p.stdout.readline(LIMIT + 1)
            if not line.endswith(b"\n"):
                raise ValueError()
            message = json.loads(line)
            try:
                reply = encode(invoke(message, config))
                if len(reply) >= 1048576:
                    raise ValueError()
            except Exception:
                reply = encode(failure(message.get("id")))
            p.communicate(reply, timeout=5)
        finally:
            if p.poll() is None:
                p.kill()


def take_notice(fd, name, key):
    if not re.fullmatch(r"[0-9a-f]{32}\.wake", name):
        return None
    nonce = name[:-5]
    try:
        f = os.open(name, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW, dir_fd=fd)
        with os.fdopen(f, "rb", buffering=0) as stream:
            meta = os.fstat(f)
            if not stat.S_ISREG(meta.st_mode) or meta.st_size != 64 or meta.st_nlink != 1:
                return None
            if not hmac.compare_digest(stream.read(65), signature(key, nonce).encode()):
                return None
        os.unlink(name, dir_fd=fd)
        return nonce
    except OSError:
        return None


def host(config, key):
    import concurrent.futures
    import threading
    project = Path(config["project"])
    if project.resolve() != project or project in (Path("/"), Path.home()):
        raise ValueError("unsafe project")
    box = project / BOX
    box.mkdir(mode=0o700, exist_ok=True)
    fd = os.open(box, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    slots = threading.BoundedSemaphore(4)

    def process(nonce):
        try:
            serve_one(nonce, config)
        except Exception as exc:
            print("Cage transport:", type(exc).__name__, file=sys.stderr, flush=True)
        finally:
            slots.release()

    with contextlib.closing(select.kqueue()) as kq, concurrent.futures.ThreadPoolExecutor(4) as pool:
        changes = select.KQ_NOTE_WRITE | select.KQ_NOTE_DELETE | select.KQ_NOTE_RENAME
        kq.control([select.kevent(fd, filter=select.KQ_FILTER_VNODE,
                    flags=select.KQ_EV_ADD | select.KQ_EV_CLEAR, fflags=changes)], 0)
        while True:
            for name in os.listdir(fd):
                if not slots.acquire(blocking=False):
                    break
                nonce = take_notice(fd, name, key)
                if nonce:
                    pool.submit(process, nonce)
                else:
                    slots.release()
            if any(e.fflags & (select.KQ_NOTE_DELETE | select.KQ_NOTE_RENAME) for e in kq.control(None, 1, 2)):
                return


def exchange(message, project, key):
    data = encode(message)
    if len(data) > LIMIT or not Path.cwd().resolve().is_relative_to(project):
        raise ValueError("project or request size")
    nonce = secrets.token_hex(16)
    filename = nonce + ".wake"
    box = project / BOX
    if box.resolve() != box:
        raise ValueError("invalid mailbox")
    with socket.socket(socket.AF_UNIX) as server:
        server.bind("\0myteam-" + nonce)
        server.listen(1)
        server.settimeout(15)
        with contextlib.ExitStack() as cleanup:
            tmp = box / (nonce + ".tmp")
            with tmp.open("xb") as f:
                f.write(signature(key, nonce).encode())
            tmp.replace(box / filename)
            cleanup.callback((box / filename).unlink, missing_ok=True)
            with server.accept()[0] as conn:
                if struct.unpack("3i", conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))[1] != os.getuid():
                    raise PermissionError()
                conn.settimeout(86)
                conn.sendall(data)
                with conn.makefile("rb") as f:
                    return json.loads(f.readline(1048576))


def guest(config, key, ssh_only=False):
    if ssh_only:
        config["initialize"]["instructions"] = "使用 myteam_ssh 的 list 获取本项目当前权限。真实工程读写和 SSH 终端由同一项目的各工具共享。"
        config["tools/list"]["tools"] = [t for t in config["tools/list"]["tools"] if t["name"] == SSH]
    for line in sys.stdin:
        msg = {}
        try:
            msg = json.loads(line)
            if not isinstance(msg, dict) or "id" not in msg:
                continue
            method = msg.get("method")
            # Register synchronously even when the host wakes slowly. The manifest
            # comes from the installed helper and contains no credentials or data.
            if method in ("initialize", "tools/list"):
                result = {"jsonrpc": "2.0", "id": msg["id"], "result": config[method]}
                if method == "initialize":
                    version = msg.get("params", {}).get("protocolVersion")
                    if version in ("2024-11-05", "2025-03-26", "2025-06-18"):
                        result["result"]["protocolVersion"] = version
            elif method == "ping":
                result = {"jsonrpc": "2.0", "id": msg["id"], "result": {}}
            elif ssh_only and (method != "tools/call" or msg["params"]["name"] != SSH):
                result = failure(msg["id"])
            else:
                result = exchange(msg, Path(config["project"]), key)
        except Exception:
            result = failure(msg.get("id") if isinstance(msg, dict) else None)
        sys.stdout.buffer.write(encode(result))
        sys.stdout.buffer.flush()


if __name__ == "__main__":
    os.umask(0o077)
    cfg = json.loads((HERE / "config.json").read_text())
    secret = (HERE / "notice.key").read_bytes()
    if len(secret) != 32:
        raise ValueError("invalid pairing")
    if sys.argv[1:] == ["host"]:
        host(cfg, secret)
    elif sys.argv[1:] in (["guest"], ["ssh"]):
        guest(cfg, secret, sys.argv[1] == "ssh")
