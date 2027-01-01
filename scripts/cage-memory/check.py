"""Offline contract check with the real Myteam helper and a disposable database."""
import json
import io
import select
import sys
from unittest.mock import patch
from pathlib import Path
import runpy
import secrets
import sqlite3
import subprocess
import tempfile
import time

verified_cli = runpy.run_path(str(Path(__file__).with_name("runtime.py")))["verified_cli"]
with tempfile.TemporaryDirectory() as tmp, patch("subprocess.run") as sign:
    home = Path(tmp)
    applications = home / "system"
    sign.return_value.returncode = 0
    for base in (home / "Library/Application Support/Myteam/Tools", home / "Applications", applications):
        (base / "Cage.app").mkdir(parents=True)
        assert verified_cli(home, applications) == base / "Cage.app/Contents/Resources/cage"
    assert sign.call_count == 6
    sign.return_value.returncode = 1
    try:
        verified_cli(home, applications)
    except SystemExit as error:
        assert "签名" in str(error)
    else:
        raise AssertionError("invalid signature accepted")
    assert sign.call_count == 7

bridge = runpy.run_path(str(Path(__file__).with_name('bridge.py')))
managed = runpy.run_path(str(Path(__file__).with_name('managed.py')))
choose = managed['choose_project']
mounts = [Path('/work/a'), Path('/work/a/child'), managed['CHAT']]
assert choose('/work/a/child/src', mounts) == mounts[1]
for bad in ('/work/ab', '/work/a/../else', 'relative', str(managed['CHAT'])):
    try:
        choose(bad, mounts)
    except ValueError:
        pass
    else:
        raise AssertionError('invalid managed project')

# Execute the guest registration code in a fake HOME with a local Claude CLI double.
with tempfile.TemporaryDirectory() as tmp:
    home = Path(tmp).resolve()
    registry = home / '.local/share/workbench/claude-accounts'
    cli = home / '.local/bin/claude'
    cli.parent.mkdir(parents=True)
    cli.write_text("""#!/usr/bin/python3
import os,json,sys
from pathlib import Path
file=Path(os.environ['CLAUDE_CONFIG_DIR'])/'.claude.json'
config=json.loads(file.read_text())
assert sys.argv[3:6]==['--scope','user','myteam']
servers=config.setdefault('mcpServers',{})
if sys.argv[2]=='add':
    assert 'myteam' not in servers
    servers['myteam']={'command':sys.argv[7],'args':sys.argv[8:]}
else:
    del servers['myteam']
file.write_text(json.dumps(config))
""")
    cli.chmod(0o700)
    def account(name, entries):
        path = registry / name / 'config/.claude.json'
        path.parent.mkdir(parents=True)
        path.write_text(json.dumps({'mcpServers': entries, 'projects': {'keep': {}}}))
        return path

    def sync(remove=False):
        config = {k: 'YQ==' for k in ('config.json','bridge.py','notice.key')}
        result = subprocess.check_output([sys.executable, '-I', '-c', managed['REGISTER']],
                    input=json.dumps(dict(config,remove=remove)).encode(),env={'HOME':str(home),'PATH':'/usr/bin:/bin'})
        return json.loads(result)[1:]

    existing = account('other', {'myteam': {'command':'keep'}})
    original = existing.read_bytes()
    first = account('first', {'computer': {'command':'stay'}})
    assert sync() == [1,1,0]
    stamp = first.stat().st_mtime_ns
    second = account('second', {})
    assert sync() == [2,1,0] and first.stat().st_mtime_ns == stamp
    assert sync(True) == [2,1,0] and existing.read_bytes() == original
    assert json.loads(first.read_text()) == {'mcpServers':{'computer':{'command':'stay'}},'projects':{'keep':{}}}
    assert not json.loads(second.read_text())['mcpServers']
    print('PASS: Cage account discovery, idempotent registration, conflicts and removal')

# Simulate a Desktop-denied launch agent and signed notices from the VM.
with tempfile.TemporaryDirectory() as tmp:
    project = Path(tmp).resolve()
    key = secrets.token_bytes(32)
    mod = bridge["host"].__globals__
    with patch.object(Path, "mkdir", side_effect=PermissionError), patch.dict(mod, {"watch_shared": lambda c,k,f: k}):
        assert bridge["host"]({"project": str(project)}, key) == key
    box = project / bridge["BOX"]
    box.mkdir()
    nonce = secrets.token_hex(16)
    mac = bridge["signature"](key, nonce)
    notice = box / (nonce + ".wake")
    notice.write_text(mac)
    (box / ("a" * 32 + ".wake")).symlink_to(notice)
    with subprocess.Popen([sys.executable, "-I", "-c", bridge["WATCH"], str(project), box.name],
                          cwd=project, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        try:
            assert select.select([proc.stdout], [], [], 4)[0]
            line = proc.stdout.readline(128)
            assert bridge["paired_nonce"](line, key) == nonce
            assert bridge["paired_nonce"](line, secrets.token_bytes(32)) is None
            assert bridge["paired_nonce"](b"../" + line, key) is None
            notice.unlink()
            # Model Cage's stale directory snapshot: a retained descriptor still
            # points at the first listing. The watcher must reopen for round two.
            box.rename(project / "old-listing")
            box.mkdir()
            second = secrets.token_hex(16)
            (box / (second + ".wake")).write_text(bridge["signature"](key, second))
            assert select.select([proc.stdout], [], [], 4)[0]
            assert bridge["paired_nonce"](proc.stdout.readline(128), key) == second
            proc.stdin.close()
            assert proc.wait(timeout=4) == 0 and not notice.exists()
        finally:
            if proc.poll() is None:
                proc.kill()
    print("PASS: restricted Desktop fallback, paired notice, symlink refusal, clean shutdown")

helper = (Path(__file__).resolve().parents[2] / '.build/debug/myteam-memory').resolve(strict=True)

with tempfile.TemporaryDirectory(dir=helper.parents[2]) as work:
    project = str(Path(work).resolve())
    db = Path(project) / 'test.sqlite3'
    config = dict(project=project, program=str(helper), database=str(db), home=project)
    conn = sqlite3.connect(db)
    conn.executescript("""
        CREATE TABLE employees(directory);
        CREATE TABLE project_memories(seq,project,hidden,pending,kind,body,employee,tool,created,detail);
        CREATE TABLE outside_memories(id INTEGER PRIMARY KEY,seq,project,hidden DEFAULT 0,kind,body,tool,created);
        CREATE TABLE business_records(id,data);
        CREATE TABLE memory_marks(seq,retired,readers);
        CREATE TABLE tool_sessions(id,data,owner);
        CREATE TABLE tool_turns(session,key,date,reply,user,seq);
    """)
    conn.execute("INSERT INTO employees VALUES(?)", (project,))
    conn.commit()
    conn.close()

    def call(engine, name, **fields):
        msg = dict(jsonrpc="2.0", method="tools/call", id=42, params=dict(name=name, arguments=fields))
        if engine == 'claude':
            reply = bridge['invoke'](msg, config)
        else:
            fields['project'] = project
            reply = json.loads(subprocess.check_output(
                [helper, "--tool", engine, "--database", db, "--home", project],
                env={"HOME": project, "PATH": "/usr/bin:/bin"}, input=bridge["encode"](msg), timeout=10))
        result = reply["result"]
        assert not result["isError"], result
        return result["content"][0]["text"]

    tools = bridge['invoke'](dict(method="tools/list", id=1), config)["result"]["tools"]
    assert {t['name'] for t in tools} == bridge["TOOLS"]
    assert all('project' not in t["inputSchema"]["properties"] for t in tools)
    # A Myteam employee using the Cage SSH transport must not inherit the
    # standalone Claude account's memory tools, even with a crafted MCP call.
    guest_manifest = {"tools/list": {"tools": tools + [{"name": "myteam_ssh"}]},
                      "initialize": {"instructions": "standalone"}}
    stream = io.StringIO('{"id":1,"method":"tools/list"}\n'
                         '{"id":2,"method":"tools/call","params":{"name":"myteam_remember"}}\n')
    output = io.TextIOWrapper(io.BytesIO())
    with patch.object(sys, "stdin", stream), patch.object(sys, "stdout", output):
        bridge["guest"](guest_manifest, b"", ssh_only=True)
    listing, refused = map(json.loads, output.buffer.getvalue().splitlines())
    assert listing["result"]["tools"] == [{"name": "myteam_ssh"}] and "error" in refused
    print('SSH-only employee manifest and write refusal OK')
    for name, args in [('myteam_recall', {'project': '/another'}), ('other_tool', {})]:
        try:
            call('claude', name, **args)
        except ValueError as error:
            assert str(error) == 'scope'
        else:
            raise AssertionError('scope check missing')
    for writer, reader in [('codex', 'claude'), ('claude', 'cursor'), ('cursor', 'codex')]:
        marker = '交接' + secrets.token_hex(4)
        call(writer, 'myteam_remember', kind='进度', text=marker)
        assert marker in call(reader, 'myteam_recall')
        print(writer, '->', reader, 'OK')
    print('PASS: project isolation, tool scope and memory handoffs')
    # A member already working when an independent client leaves a note.
    snapshot = Path(project) / "snapshot.json"
    with sqlite3.connect(db) as test:
        after = test.execute('SELECT max(id) FROM outside_memories').fetchone()[0]
    snapshot.write_text(json.dumps(dict(member="CTO", items=[], directProject=project, directAfter=after)))
    def member_lookup():
        message = dict(id=1,method="tools/call",params=dict(name="myteam_recall",arguments={}))
        return subprocess.check_output([helper, "--tool", "claude", "--database", db, "--recall", snapshot],
            input=bridge["encode"](message), timeout=8).decode()
    assert marker not in member_lookup()
    live = "hot-" + secrets.token_hex(8)
    call("codex", "myteam_remember", kind="进度", text=live)
    with sqlite3.connect(db) as test:
        for seq, name, folder, hidden in [(71,"withdrawn",project,0), (72,"hidden",project,1),
                                          (73,"elsewhere",project+"/other",0), (74,"reserved",project,0)]:
            test.execute("INSERT INTO outside_memories(seq,project,hidden,kind,body,tool,created) VALUES(?,?,?,'进度',?,'Codex',1)",
                         (seq,folder,hidden,name))
        test.execute("INSERT INTO memory_marks VALUES(71,1,'[]'),(74,0,'[1]')")
    data = member_lookup()
    assert live in data and not any(k in data for k in [marker, "withdrawn","hidden","elsewhere","reserved"]), data
    main = project
    linked = Path(project) / "checkout"
    admin = Path(project) / ".git/worktrees/test"
    admin.mkdir(parents=True)
    linked.mkdir()
    (linked/".git").write_text("gitdir: " + str(admin))
    (admin/"commondir").write_text("../..")
    (admin/"gitdir").write_text(str(linked/".git"))
    with sqlite3.connect(db) as test:
        test.execute("INSERT INTO tool_sessions(data) VALUES(?)", (json.dumps({"folder":str(linked)}),))
    project = str(linked)
    assert live in call("cursor", "myteam_recall")
    (admin/"gitdir").write_text(str(linked/"wrong"))
    assert live not in call("cursor", "myteam_recall")
    project = main
    print("PASS: live direct notes, withheld and retired notes, verified worktree routing")
    # A newly shared directory starts its own memory even under a known parent.
    new = Path(project) / 'new'
    new.mkdir()
    config.update(project=str(new), guest=True, managed=True)
    marker = '新项目交接' + secrets.token_hex(4)
    call('claude', 'myteam_remember', kind='进度', text=marker)
    assert marker in call('claude', 'myteam_recall')
    assert marker not in call('codex', 'myteam_recall')
    project = str(new)
    assert marker in call('codex', 'myteam_recall')
    print('PASS: new Cage project notes, nearest shared root and parent isolation')

# Exercise the very same worker with a disposable HOME. No SSH or model invocation.
worker = (Path(__file__).resolve().parents[2] / "Sources/MyteamCore/RemoteDevelopment.swift").read_text().split('static let remoteWorker = #"""')[1].split('"""#')[0]
with tempfile.TemporaryDirectory() as tmp:
    home = Path(tmp).resolve()
    root = home / "source"
    root.mkdir()
    source = root / "stats.py"
    source.write_text("value = 1\n")

    def dev(action, fails=False, **fields):
        request = dict(action=action, folder=str(root), file=source.name, id="fixture", **fields)
        result = json.loads(subprocess.check_output(
            [sys.executable, "-IS", "-c", worker], cwd=root, timeout=8,
            input=json.dumps(request).encode(), env=dict(HOME=str(home), PATH="/usr/bin:/bin")))
        assert ("error" in result) == fails, result
        return result["report"]

    def revision(report):
        return report.splitlines()[1].split("=")[1]

    rev = revision(dev("read"))
    changed = revision(dev("edit", revision=rev, before="1", after="2"))
    assert changed != rev and "+value = 2" in dev("diff") and source.read_text() == "value = 1\n"
    dev("edit", True, revision=rev, before="2", after="3")
    dev("test", True, revision=rev, test="assert False")
    dev("edit", True, revision=changed, before="missing", after="3")
    source.write_text("value = 4\n")
    assert revision(dev("read")) != changed and "无改动" in dev("diff")
    source.unlink()
    source.symlink_to(Path(tmp) / "outside")
    dev("read", True)
    print("PASS: remote copy, revision conflicts, diff, source drift and link rejection")

# No hardware, live credentials or accounts. Tracked files are fixtures in a new Git root.
with tempfile.TemporaryDirectory() as tmp:
    home = Path(tmp).resolve()
    root = home / 'fixture'
    root.mkdir()
    subprocess.run(['/usr/bin/git', 'init', '-q'], cwd=root,check=True)
    source = root / 'stats.py'
    body = '#中文\n' * 8000 + 'value = 1\n'
    source.write_text(body)
    (root/'secrets.py').write_text("sensitive")
    (root/'foo.py').symlink_to(source)
    (root/'ignored.txt').write_text("skip")
    subprocess.run(['/usr/bin/git','add','--all'],cwd=root,check=True)
    (root/'untracked.py').write_text('untracked')
    def project(action,fail=False,**params):
        msg=dict(action=action,projectMode=True,id='fixture',folder=str(root),**params)
        reply=json.loads(subprocess.check_output([sys.executable,'-IS','-c',worker],input=json.dumps(msg).encode(),
            env=dict(HOME=str(home),PATH='/usr/bin:/bin'),cwd=root,timeout=10))
        assert ('error' in reply)==fail, str(reply)[:180]
        if fail: return
        first,data=reply['report'].split('\n',1)
        return first.split('=')[1],data
    rev,tree=project('tree')
    assert tree=='stats.py '+str(len(body.encode())),tree
    # Simulate another agent holding a shared snapshot while the first page is requested.
    import os, fcntl
    lock=os.open(next((home/'.myteam-dev/fixture').glob('project-*')),os.O_RDONLY)
    try:
        fcntl.flock(lock,fcntl.LOCK_SH)
        page=project('read',path='stats.py')[1]
    finally:
        os.close(lock)
    content=''
    while page.startswith('nextOffset='):
        cursor,part=page.split('\n',1)
        content+=part
        page=project('read',path='stats.py',offset=int(cursor.split('=')[1]))[1]
    assert content+page==body
    rev2,_=project('edit',path='stats.py',revision=rev,before='value = 1',after='value = 2')
    project('edit',True,path='stats.py',revision=rev,before='2',after='3')
    rev3,_=project('edit',revision=rev2,path='src/new.cpp',before='',after='int value=2;\n')
    assert rev2!=rev3 and not (root/'src').exists() and source.read_text()==body
    for path in ['../outside.cpp','/tmp/x.cpp','foo.py','secrets.py','untracked.py','a/.git/x.cpp','x.cpp;ls','a//b.cc']:
        project('edit',True,revision=rev3,path=path,before='',after='x')
    project('test',True,revision=rev2,sources=['src/new.cpp'])
    project('test',True,revision=rev3,sources=['-I/usr'])
    project('test',True,revision=rev3,sources=['../outside.cpp'])
    assert '+++ b/src/new.cpp' in project('diff',path='src/new.cpp')[1]
    source.write_text("changed on site")
    project("read",True,path='stats.py')
    print('PASS: tracked project, large UTF-8 pages, multiple files, stale writes/tests, unsafe paths and compiler arguments')

    # A single real checkout shared across tool processes, separate from the saved overlay.
    subprocess.run(['/usr/bin/git','-c','user.email=fixture@invalid','-c','user.name=Fixture',
                    '-c','commit.gpgsign=false','-c','core.hooksPath=/dev/null','commit','-qm','fixture'],
                   cwd=root,check=True)
    def direct(action,fail=False,terminal=False,**params):
        params.setdefault('engine','Codex')
        request=dict(action=action,projectMode=True,direct=True,terminal=terminal,id='fixture',folder=str(root),**params)
        reply=json.loads(subprocess.check_output([sys.executable,'-IS','-c',worker],cwd=root,
            input=json.dumps(request).encode(),env=dict(HOME=str(home),PATH='/usr/bin:/bin'),timeout=8))
        assert ('error' in reply)==fail, str(reply)[:180]
        return reply['report']
    direct('edit',path='notes/test.md',before='',after='codex\n')
    actual=root/'notes/test.md'
    assert actual.read_text()=='codex\n'
    actual.chmod(0o755)
    rev=direct('read',path='notes/test.md').splitlines()[0].split('=')[1]
    direct('edit',path='notes/test.md',revision=rev,before='codex',after='claude')
    assert actual.read_text()=='claude\n' and actual.stat().st_mode&0o777==0o755
    direct('edit',True,path='notes/test.md',revision=rev,before='claude',after='stale')
    direct('edit',path='notes/test.md',before='claude',after='cursor')
    assert '+cursor' in direct('diff',path='notes/test.md')
    assert 'notes/test.md' in direct('tree')
    assert 'src/new.cpp' not in direct('tree')
    for path in ['../outside.py','/tmp/test.txt','.git/config','foo.py']:
        direct('edit',True,path=path,before='',after='no')
    direct('exec',True,command='exit 0')
    assert 'exit=0\ncursor\n' in direct('exec',terminal=True,command='cat notes/test.md')
    assert 'exit=7\n' in direct('exec',terminal=True,command='exit 7')
    assert source.read_text()=='changed on site'
    def task(action,**params):
        return json.loads(direct(action,terminal=True,**params))
    direct('jobs',True)
    direct('logs',True,terminal=True,job='../bad')
    # Keep the producer alive until all three owners have observed the same job.
    # A fixed sleep can finish before the first log read on a cold CI host.
    gate=root/'.continue-long-test'
    cmd=("printf '开始\\n'; n=0; "
         "while [ ! -f .continue-long-test ]; do "
         "n=$((n+1)); [ $n -lt 600 ] || exit 124; sleep 0.1; done; "
         "printf '接力成功\\n'; exit 9")
    key='long_test'
    try:
        original=task('exec',job=key,command=cmd)
        assert original['status']=='running',original
        assert task('start',job=key,command=cmd)['pid']==original['pid']
        direct('start',True,terminal=True,job=key,command='exit 1')
        read=task('logs',job=key,offset=0,wait=3)
        assert read['output']=='开始\n' and read['nextOffset']==7, read
        for actor in ('Claude','Cursor','Codex'):
            info=task('takeover',job=key,engine=actor,note='next')
            assert info['owner']==actor and info['pid']==original['pid']
    finally:
        gate.touch()
    read=task('logs',job=key,offset=7,wait=3)
    assert read['output']=='接力成功\n'
    if read['status']=='running': read=task('logs',job=key,offset=read['nextOffset'],wait=2)
    assert read['exit']==9 and len(read['history'])==3
    key=task('start',command='exec sleep 20')['job']
    assert key in [x['job'] for x in task('jobs')['jobs']]
    task('takeover',job=key,engine='Cursor')
    direct('stop',True,terminal=True,job=key)
    task('stop',job=key,engine='Cursor')
    stopped=task('logs',job=key,wait=6)
    assert stopped['status']=='stopped',stopped
    print('PASS: detached exec, duplicate request, UTF8 resume, three owners, nonzero exit and stop')
    print('PASS: same checkout write-through, handoff, diff, permissions, terminal output and exit status')

# A shared Mac connection starts in the login directory, without a Git checkout.
with tempfile.TemporaryDirectory() as tmp:
    home = Path(tmp).resolve()
    def login(actor, action, **fields):
        request = dict(action=action, id="mac-fixture", folder="", direct=True, terminal=True,
                       engine=actor, projectMode=False, **fields)
        result = json.loads(subprocess.check_output([sys.executable, "-IS", "-c", worker],
            cwd=home, input=json.dumps(request).encode(), timeout=10,
            env=dict(HOME=str(home), PATH="/usr/bin:/bin")))
        assert "error" not in result, result
        return result["report"]
    assert "exit=0" in login("codex", "exec", job="one", command="printf ok > sample")
    assert "exit=0" in login("claude", "exec", job="two", command="printf done >> sample")
    assert "okdone" in login("cursor", "exec", job="three", command="cat sample")
    assert json.loads(login("claude", "jobs"))["total"] == 3
    print("PASS: shared SSH login directory, three tools and common jobs without Git")
