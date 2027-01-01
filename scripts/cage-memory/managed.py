"""Single app-owned relay for standalone Cage Claude accounts. No project files."""
import base64
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import runpy
import secrets
import select
import subprocess
import sys
import threading
import time

HERE = Path(__file__).resolve().parent
bridge = runpy.run_path(str(HERE / 'bridge.py'))
verify = runpy.run_path(str(HERE / 'runtime.py'))['verified_cli']
ROOT = Path.home() / 'Library/Application Support/Myteam'
CHAT = ROOT.parent / 'Myteam Cage Chat'
PRIVATE = ROOT / 'CageMemory/managed'
PYTHON = '/usr/bin/python3'

# Executed in the VM. Register the same stdio command once per Claude account.
# Never edit Claude's config JSON directly, or take over a third-party server.
REGISTER = r"""
import base64,json,os,subprocess,sys,tempfile
from pathlib import Path
os.umask(0o077)
data = json.load(sys.stdin)
home = Path.home()
base = home / '.local/share/workbench/claude-accounts'
folder = home / '.local/share/myteam-mcp/managed'
cli = home / '.local/bin/claude'
command = ['/usr/bin/python3', '-I', str(folder / 'bridge.py'), 'guest']
remove = data.get('remove', False)
if folder.resolve() != folder or base.resolve() != base:
    raise ValueError('unexpected paths')
if not remove:
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    for name in ['bridge.py', 'config.json', 'notice.key']:
        src = base64.b64decode(data[name])
        target = folder / name
        if target.is_file() and not target.is_symlink() and target.read_bytes() == src:
            continue
        with tempfile.NamedTemporaryFile(dir=folder, delete=False) as f:
            f.write(src)
        os.replace(f.name, target)
ok = conflict = failed = 0
for account in sorted(base.glob('*/config')):
    cfg = account / '.claude.json'
    if not account.is_dir() or cfg.resolve() != cfg or not cfg.is_file():
        continue
    def entry():
        return json.loads(cfg.read_text()).get('mcpServers', {}).get('myteam')
    def owned(item):
        return isinstance(item,dict) and [item.get('command')] + item.get('args',[]) == command
    try:
        existing = entry()
        if existing is not None and not owned(existing):
            conflict += 1
            continue
        if (existing is None) != remove:
            args = ['remove' if remove else 'add', '--scope', 'user', 'myteam']
            if not remove:
                args += ['--'] + command
            subprocess.run([cli, 'mcp'] + args, env={**os.environ,'CLAUDE_CONFIG_DIR':str(account)},
                           capture_output=True, timeout=15, check=True, stdin=subprocess.DEVNULL)
        if (entry() is None if remove else owned(entry())):
            ok += 1
        else:
            failed += 1
    except (ValueError, OSError, TypeError, AttributeError, subprocess.SubprocessError):
        failed += 1
if remove and not failed:
    for name in ['bridge.py', 'config.json', 'notice.key']:
        (folder / name).unlink(missing_ok=True)
print(json.dumps([str(folder),ok,conflict,failed]))
"""


def mounts(cli):
    report = subprocess.run([cli, 'agent', 'doctor'], capture_output=True, timeout=12, check=True)
    env = json.loads(report.stdout)['data']['environment']
    if not env.get('vm_running'):
        return []
    return [p for p in map(Path, env.get('projects') or []) if p.is_absolute() and
            p not in (Path('/'), Path.home()) and p.resolve() == p and p.is_dir()]


def choose_project(cwd, projects):
    path = Path(cwd)
    if not path.is_absolute() or '..' in path.parts:
        raise ValueError('invalid directory')
    choices = [p for p in projects if path.is_relative_to(p) and p != CHAT]
    if not choices:
        raise ValueError('not a shared project')
    return max(choices, key=lambda p: len(p.parts))


def settings(cli, project):
    return dict(cage=str(cli), database=str(ROOT / 'team.sqlite3'), project=str(project),
                program=str(ROOT / 'bin/myteam-memory'), guest=True, managed=True,
                home=str(PRIVATE / 'empty-home'))


def register(config, key, remove=False):
    payload = {'remove': remove}
    if not remove:
        manifest = {'project':config['project'], 'managed':True}
        for method in ('initialize','tools/list'):
            manifest[method] = bridge['invoke']({'method':method,'id':1}, config)['result']
        for name, content in [('config.json', bridge['encode'](manifest)), ('notice.key', key),
                              ('bridge.py', (HERE / 'bridge.py').read_bytes())]:
            payload[name] = base64.b64encode(content).decode()
    cmd = [config['cage'], 'run', '--workdir', config['project'], PYTHON, '-I', '-c', REGISTER]
    reply = subprocess.run(cmd, input=bridge['encode'](payload), timeout=70, check=True, capture_output=True)
    folder, ok, conflict, failed = json.loads(reply.stdout.splitlines()[-1])
    if not Path(folder).is_absolute() or not folder.endswith('/.local/share/myteam-mcp/managed'):
        raise ValueError('unexpected guest path')
    status = f'已接入 {ok} 个账号 · 共享新项目后新开对话即可使用'
    if conflict:
        status += f' · 保留 {conflict} 个同名配置'
    if failed:
        status += f' · {failed} 个待重试'
    if not remove:
        print(status, flush=True)
    return folder


def listen(config, key, stop):
    folder = register(config, key)
    workdir = config['project']
    cmd = [config['cage'], 'run', '--workdir', workdir, PYTHON, '-I', '-c',
           bridge['WATCH'], workdir, str(Path(folder) / bridge['BOX'])]
    def resolve(message):
        if stop.is_set():
            raise ValueError('stopped')
        project = choose_project(message.pop('cwd'), mounts(config['cage']))
        return settings(config['cage'], project)

    slots = threading.BoundedSemaphore(4)
    def handle(nonce):
        try:
            bridge['serve_one'](nonce, config, resolve)
        finally:
            slots.release()

    with ThreadPoolExecutor(4) as pool, subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, bufsize=0) as proc:
        try:
            next_sync = time.monotonic() + 45
            while not stop.is_set() and proc.poll() is None:
                if select.select([proc.stdout], [], [], 1)[0]:
                    line = proc.stdout.readline(128)
                    if not line:
                        break
                    nonce = bridge['paired_nonce'](line, key)
                    if nonce and slots.acquire(blocking=False):
                        pool.submit(handle, nonce)
                if time.monotonic() >= next_sync:
                    if Path(workdir) not in mounts(config['cage']):
                        break
                    register(config, key)
                    next_sync = time.monotonic() + 45
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    proc.kill()


def main():
    os.umask(0o077)
    PRIVATE.mkdir(parents=True, exist_ok=True, mode=0o700)
    keyfile = PRIVATE / 'notice.key'
    if not keyfile.exists():
        with keyfile.open('xb') as stream:
            stream.write(secrets.token_bytes(32))
    key = keyfile.read_bytes()
    if len(key) != 32:
        raise ValueError('pairing')
    stop = threading.Event()
    remove = threading.Event()
    def lease():
        if sys.stdin.buffer.readline(16) == b'remove\n':
            remove.set()
        stop.set()
    threading.Thread(target=lease, daemon=True).start()
    while not stop.is_set():
        try:
            cli = verify(Path.home())
            projects = mounts(cli)
            if projects:
                config = settings(cli, CHAT if CHAT in projects else projects[0])
                listen(config, key, stop)
            else:
                print('等待 Cage 启动并共享项目', flush=True)
        except (Exception, SystemExit):
            print('等待 Cage 就绪，稍后自动重连', flush=True)
        stop.wait(10)
    if remove.is_set():
        cli = verify(Path.home())
        projects = mounts(cli)
        if projects:
            register(settings(cli, CHAT if CHAT in projects else projects[0]), key, True)


if __name__ == '__main__':
    main()
