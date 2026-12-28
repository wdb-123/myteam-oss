import Foundation

extension ProjectSSH {
    func develop(_ action: String, _ input: [String: Any], actor: String, mac: MacSSH? = nil) throws -> String {
        guard mac != nil || projectMode || developmentFile != nil else { throw ClientError("请在 SSH 主机中授权开发。") }
        var fields = Set(["action","id"])
        if projectMode && ["tree","read","edit","test","diff","draftDiff"].contains(action) && input["path"] != nil { fields.insert("path") }
        if directMode && input["revision"] != nil && ["edit","test"].contains(action) { fields.insert("revision") }
        switch action {
        case "exec", "start", "jobs", "logs", "takeover", "stop":
            guard mac != nil || terminalEnabled else { throw ClientError("请先授权 SSH 终端。") }
            switch action {
            case "exec", "start":
                fields.insert("command")
                for key in ["job","label"] where input[key] != nil { fields.insert(key) }
            case "jobs": if input["offset"] != nil { fields.insert("offset") }
            case "logs":
                fields.insert("job")
                for key in ["offset","wait"] where input[key] != nil { fields.insert(key) }
            default:
                fields.insert("job")
                if action == "takeover", input["note"] != nil { fields.insert("note") }
            }
        case "draftDiff" where directMode:
            if input["offset"] != nil { fields.insert("offset") }
        case "edit":
            fields.formUnion(["before","after"])
            if !directMode { fields.insert("revision") }
        case "test":
            if !directMode { fields.insert("revision") }
            fields.insert(projectMode && input["sources"] != nil ? "sources" : "test")
        case "tree" where projectMode, "read", "diff":
            if input["offset"] != nil { fields.insert("offset") }
        default: throw ClientError("当前主机未启用该操作，请查看 SSH 主机授权。")
        }
        guard fields == Set(input.keys), input.allSatisfy({ key,value in
            switch key {
            case "offset", "wait": return value is Int
            case "sources": return value is [String]
            default: return value is String
            }
        }) else { throw ClientError("请核对操作参数。exec 只需 id 和 command，edit 使用 before 和 after。") }
        var request = input
        request["engine"] = actor
        request["file"] = developmentFile
        request["folder"] = folder
        request["projectMode"] = projectMode
        request["direct"] = mac != nil || directMode
        request["terminal"] = mac != nil || terminalEnabled
        let payload = try JSONSerialization.data(withJSONObject: request)
        let bytes: Data
        if let mac {
            bytes = try Self.runSSH(mac.arguments + [Self.workerCommand], payload)
        } else {
            bytes = try execute(payload)
        }
        guard let result = try? JSONDecoder().decode([String:String].self, from: bytes),
              let report = result["report"] else { throw ClientError("无法核实开发结果。") }
        if result["error"] != nil { throw ClientError(report) }
        if action == "exec", !report.hasPrefix("{") {
            let lines = report.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
            guard lines.count == 3, lines[0].hasPrefix("cwd="), lines[1] == "exit=0",
                  mac != nil || lines[0] == "cwd=" + folder else { throw ClientError(report) }
        }
        return report
    }

    // Static bootstrap only. Source, substitutions and tests are data on stdin, never shell syntax.
    static let remoteWorker = #"""
import difflib, fcntl, hashlib, json, os, stat, subprocess, sys, tempfile
from pathlib import Path

# Only the isolated child compiles or executes submitted text. No repository imports.
child = r'''
import ast, ctypes as c, errno, json, os, resource, socket, sys, time, types
sys.path.append('/usr/lib/python3/dist-packages')
import numpy as np
import importlib.util
source, checks, modules, filename = json.load(sys.stdin)
def require(ok):
    if not ok: raise RuntimeError("isolation unavailable")
for limit, value in [(resource.RLIMIT_CPU, 2), (resource.RLIMIT_AS, 768*1024**2),
                     (resource.RLIMIT_CORE, 0), (resource.RLIMIT_FSIZE, 2048)]:
    resource.setrlimit(limit,(value,value))
require(len(os.listdir('/proc/self/task')) == 1)
lib = c.CDLL('libseccomp.so.2')
lib.seccomp_init.restype = c.c_void_p
ctx = c.c_void_p(lib.seccomp_init(0x00050000 | errno.EPERM))
require(ctx.value and c.CDLL(None).prctl(38,1,0,0,0)==0)
for name in b'read write close fstat lseek brk mmap munmap mremap mprotect madvise futex clock_gettime gettimeofday getpid gettid rt_sigaction rt_sigprocmask rt_sigreturn sigaltstack sched_yield exit exit_group getrandom'.split():
    nr = lib.seccomp_syscall_resolve_name(name)
    if nr >= 0: require(lib.seccomp_rule_add(ctx,0x7fff0000,nr,0)==0)
# Metadata probes outside the virtual source tree see an absent path. Never expose host metadata.
for name in b'newfstatat statx stat lstat readlink readlinkat'.split():
    nr = lib.seccomp_syscall_resolve_name(name)
    if nr >= 0: require(lib.seccomp_rule_add(ctx,0x00050000 | errno.ENOENT,nr,0)==0)
require(lib.seccomp_load(ctx)==0)
for probe in (lambda: os.open('/etc/hostname', os.O_RDONLY), socket.socket):
    try: probe()
    except OSError as e: require(e.errno == errno.EPERM)
    else: require(False)
print('isolated',flush=True)
try:
    candidate = types.ModuleType("candidate")
    candidate.__file__='/workspace/'+filename
    sys.modules['candidate']=candidate
    bytecode = compile(source,candidate.__file__,'exec')
    tree = ast.parse(checks)
    if not any(isinstance(n,ast.Assert) for n in tree.body):
        raise ValueError("需要顶层 assert 断言")
    program = compile(tree,'checks.py','exec')
    print('compiled',flush=True)
    class MemoryLoader:
        def find_spec(self,fullname,path=None,target=None):
            name=fullname.replace('.','/')
            for prefix in ('','src/'):
                for suffix in ('.py','/__init__.py'):
                    key=prefix+name+suffix
                    if key in modules:
                        return importlib.util.spec_from_loader(fullname,self,origin=key,is_package=suffix!='.py')
        def create_module(self,spec): return None
        def exec_module(self,module):
            key=module.__spec__.origin
            module.__file__='/workspace/'+key
            exec(compile(modules[key],module.__file__,'exec'),vars(module))
    sys.meta_path.append(MemoryLoader())
    exec(bytecode,vars(candidate))
    exec(program,dict(candidate=candidate,np=np,time=time))
    print('passed',flush=True)
except BaseException as e:
    tb = e.__traceback__
    while tb.tb_next: tb=tb.tb_next
    print(type(e).__name__,getattr(e,'lineno',None) or tb.tb_lineno,str(e)[:240],flush=True)
    sys.exit(1)
'''

def require(ok,msg):
    if not ok: raise ValueError(msg)

def read(path):
    with os.fdopen(os.open(path,os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK),'rb') as f:
        st=os.fstat(f.fileno())
        require(stat.S_ISREG(st.st_mode) and st.st_nlink==1,'只允许独立常规文件')
        data=f.read(min(st.st_size+1,134217729))
        require(len(data)<=134217728,'开发文件超过 128 MiB')
        return data.decode('utf8')

def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()

def save(path,text):
    require(len(text.encode())<=134217728,'副本超过 128 MiB')
    with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as tmp:
        tmp.write(text.encode())
    os.replace(tmp.name,path)

# A one-shot supervisor permits only the initial exec of the static test program.
# The listener closes immediately; even global constructors run under the filter.
runner = r'''
import array, ctypes as c, errno, os, resource, socket, sys, signal
signal.alarm(6)
def require(ok):
    if not ok: raise RuntimeError("isolation failed")
lib=c.CDLL("libseccomp.so.2")
lib.seccomp_init.restype=c.c_void_p
a,b=socket.socketpair()
pid=os.fork()
if not pid:
    a.close()
    for limit,value in [(resource.RLIMIT_CPU,3),(resource.RLIMIT_AS,512*1024**2),
                        (resource.RLIMIT_CORE,0),(resource.RLIMIT_FSIZE,32768)]:
        resource.setrlimit(limit,(value,value))
    fd=os.open('./program',os.O_RDONLY)
    ctx=c.c_void_p(lib.seccomp_init(0x00050000|errno.EPERM))
    require(ctx.value and c.CDLL(None).prctl(38,1,0,0,0)==0)
    for name in b'read write writev close fstat lseek brk mmap munmap mremap mprotect madvise futex clock_gettime gettimeofday getpid gettid rt_sigaction rt_sigprocmask rt_sigreturn sigaltstack sched_yield exit exit_group getrandom set_tid_address set_robust_list rseq arch_prctl prlimit64 sendmsg execveat'.split():
        nr=lib.seccomp_syscall_resolve_name(name)
        if nr>=0: require(lib.seccomp_rule_add(ctx,0x7fc00000 if name==b'execveat' else 0x7fff0000,nr,0)==0)
    require(lib.seccomp_load(ctx)==0)
    listener=lib.seccomp_notify_fd(ctx)
    require(listener>=0)
    b.sendmsg([b'1'],[(socket.SOL_SOCKET,socket.SCM_RIGHTS,array.array('i',[listener]))])
    os.close(listener)
    b.close()
    os.execve(fd,['program'],{})
    os._exit(125)
b.close()
msg,anc,flags,addr=a.recvmsg(1,socket.CMSG_SPACE(4))
require(msg==b'1' and len(anc)==1)
listener=array.array('i',anc[0][2])[0]
a.close()
req,reply=c.c_void_p(),c.c_void_p()
require(lib.seccomp_notify_alloc(c.byref(req),c.byref(reply))==0)
require(lib.seccomp_notify_receive(listener,req)==0)
require(c.c_uint32.from_address(req.value+8).value==pid)
c.c_uint64.from_address(reply.value).value=c.c_uint64.from_address(req.value).value
c.c_uint32.from_address(reply.value+20).value=1
require(lib.seccomp_notify_respond(listener,reply)==0)
os.close(listener)
_,status=os.waitpid(pid,0)
sys.exit(0 if status==0 else 1)
'''

import re, resource, signal, time
EXT={'.cpp','.cc','.cxx','.h','.hpp','.hh','.hxx','.ipp','.tpp','.py','.c'}
def safe(name):
    return (isinstance(name,str) and len(name)<=512 and Path(name).suffix in EXT
        and all(re.fullmatch(r'[\w][\w.+-]*',x) for x in name.split('/'))
        and not re.search(r'(?i)(^|/)(credentials?|secrets?|private_key|tokens?|passwords?)(\.|/|$)',name))

def compile_cpp(files,units):
    require(isinstance(units,list) and 1<=len(units)<=64 and all(safe(n) and n in files and
            n.endswith(('.cc','.cpp','.cxx')) for n in units),'sources 只接受工程内的 C++ 源文件数组')
    def limits():
        resource.setrlimit(resource.RLIMIT_CPU,(20,20))
        resource.setrlimit(resource.RLIMIT_AS,(1024**3,1024**3))
        resource.setrlimit(resource.RLIMIT_FSIZE,(64*1024**2,64*1024**2))
        resource.setrlimit(resource.RLIMIT_CORE,(0,0))
    with tempfile.TemporaryDirectory() as tmp:
        # Build from materialized regular files only. Do not run project generators, hooks or build scripts.
        for name,src in files.items():
            if name.endswith('.py') or (name.endswith(('.cc','.cpp','.cxx')) and name not in units): continue
            clean=re.sub(r'\\[ \t]*\r?\n','',src)
            require(not re.search(r'(?i)(?:\b_*asm_*\b|\.incbin|%:|\?\?|__has_include|_Pragma|#\s*(?:embed|import|include_next))',clean),
                    '不支持内联汇编或动态预处理 '+name)
            for line in clean.splitlines():
                if '#' not in line: continue
                directive=line.split('#',1)[1].strip()
                if re.match(r'(if|ifdef|ifndef|elif|endif|else|define|undef|error|warning|line)\b|pragma\s+once\b',directive): continue
                match=re.fullmatch(r'include\s*(?:<([\w.+/-]+)>|"([\w.+/-]+)")\s*(?://.*)?',directive)
                if not match and not re.search(r'include|embed|import|[/\\*]',directive): continue
                require(match and all(part and not part.startswith('.') for part in (match.group(1) or match.group(2)).split('/')),
                        '只支持工程内或系统头文件，请用普通相对路径 '+name)
            target=Path(tmp)/name
            target.parent.mkdir(parents=True,exist_ok=True)
            target.write_text(src)
        compiler=['/usr/bin/g++','-std=c++17','-static','-iquote','.','-iquote','include','-iquote','src',
                  '-fmax-errors=4',*units,'-o','program']
        with tempfile.TemporaryFile() as log:
            proc=subprocess.Popen(compiler,cwd=tmp,env=dict(PATH='/usr/bin:/bin',TMPDIR=tmp),
                stdin=subprocess.DEVNULL,stdout=log,stderr=log,preexec_fn=limits,start_new_session=True)
            try: proc.wait(timeout=40)
            except subprocess.TimeoutExpired:
                os.killpg(proc.pid,signal.SIGKILL)
                proc.wait()
                raise ValueError('C++ 编译超时')
            log.seek(0)
            require(proc.returncode==0,'C++ 编译失败 '+log.read(3000).decode('utf8','replace'))
        with tempfile.TemporaryFile() as log:
            result=subprocess.run(['/usr/bin/python3','-IS','-c',runner],cwd=tmp,timeout=9,
                stdin=subprocess.DEVNULL,stdout=log,stderr=log)
            log.seek(0)
            output=log.read(3000).decode('utf8','replace')
            require(result.returncode==0,'C++ 隔离启动或测试失败 '+output)
        return 'G++ C++17 编译链接成功，隔离测试退出码 0，单元 '+', '.join(units)+'\n'+output

def python_test(work,rev,text,checks,modules,filename):
    require(isinstance(checks,str) and checks.strip(),'需要 Python 断言')
    with tempfile.TemporaryFile() as out:
        result=subprocess.run(['/usr/bin/python3','-IS','-c',child],cwd=work,timeout=6,
            input=json.dumps([text,checks,modules,filename]).encode(),stdout=out,stderr=subprocess.DEVNULL)
        out.seek(0)
        lines=out.read(2048).decode('utf8','replace').splitlines()
    require(lines[:1]==['isolated'],'隔离启动失败，未执行代码。需要 Linux、Python 3.10+、NumPy 和 libseccomp。')
    require(result.returncode==0 and lines[1:2]==['compiled'] and lines[-1:] == ['passed'],
            '编译或测试失败 '+ ' '.join(lines[1:])[:400])
    save(work/('checks-'+rev+'.py'),checks)
    return 'Python '+sys.version.split()[0]+' 字节码编译及隔离测试通过'

def page(p,detail):
    start=p.get('offset',0)
    require(type(start) is int and 0<=start<=len(detail),'无效 offset')
    end=start+12000
    return (f'nextOffset={end}\n' if end<len(detail) else '')+detail[start:end]

def workspace(p,tag):
    work=Path.home()
    require(tag.startswith('jobs-') or not (work/'.myteam-dev').is_relative_to(Path.cwd()),'请指定独立工程目录')
    for part in ('.myteam-dev',p['id'],tag):
        work=work/part
        work.mkdir(mode=0o700,exist_ok=True)
        st=work.lstat()
        require(stat.S_ISDIR(st.st_mode) and st.st_uid==os.getuid() and not st.st_mode&0o077
                and work.resolve()==work,'开发目录异常')
    fd=os.open(work,os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    # Keep the lock until this short-lived worker exits. Readers see a complete index.
    mode=fcntl.LOCK_SH if p.get("projectMode") and p["action"]!="edit" else fcntl.LOCK_EX
    deadline=time.monotonic()+9
    while True:
        try:
            fcntl.flock(fd,mode|fcntl.LOCK_NB)
            break
        except BlockingIOError:
            require(time.monotonic()<deadline,"工程正在写入或测试，请稍后重读版本")
            time.sleep(0.04)
    return work

def git(*args):
    return subprocess.check_output(['/usr/bin/git','--no-optional-locks','-c','core.fsmonitor=false',*args],
                timeout=6,stderr=subprocess.DEVNULL)

def project(p):
    root=Path.cwd()
    require(git('rev-parse','--show-toplevel').decode().strip()==str(root),'必须指定 Git 工程根目录')
    work=workspace(p,'project-'+digest(str(root)))
    index=work/'edits.json'
    state=json.loads(read(index)) if index.exists() else {}
    originals={}
    size=0
    for raw in git('ls-files','-z','--cached').split(b'\0'):
        name=os.fsdecode(raw)
        if not safe(name): continue
        path=root/name
        if not path.is_file() or path.resolve()!=path or path.lstat().st_nlink!=1: continue
        size+=path.stat().st_size
        require(size<=128*1024**2,'源码总量超过 128 MiB，请使用较小工程')
        try: originals[name]=read(path)
        except UnicodeDecodeError: continue
    files=originals.copy()
    for name,entry in state.items():
        require(safe(name) and entry['base']==digest(json.dumps(originals.get(name))), '现场源文件发生变化，请保留旧副本并重新授权 '+name)
        files[name]=entry['text']
    def revision():
        h=hashlib.sha256(str(work).encode())
        for name in sorted(files):
            h.update((name+'\0'+digest(files[name])).encode())
        return h.hexdigest()[:24]
    action=p['action']
    name=p.get('path','')
    require(isinstance(name,str),'路径错误')
    if action in ('edit','test'): require(p['revision']==revision(),'工程版本变化，请重新 tree 或 read')
    if action=='tree':
        def entry(n):
            mark=('M ' if n in originals else 'A ') if n in state else ''
            return mark+n+' '+str(len(files[n].encode()))
        detail='\n'.join(entry(n) for n in sorted(files) if n.startswith(name))
    elif action=='read':
        require(name in files,'未找到授权源码，请先 tree')
        detail=files[name]
    elif action=='edit':
        require(safe(name),'仅允许工程内相对源码路径')
        old,new=p['before'],p['after']
        require(isinstance(old,str) and isinstance(new,str) and old!=new and '\0' not in new,'需要不同的原文和替换文本')
        if name not in files:
            require(not old and not (root/name).exists() and (root/name).resolve()==root/name,'新建文件需空 before，不可覆盖本地文件')
            text=new
        else:
            require((old or not files[name]) and files[name].count(old)==1,'原文必须唯一')
            text=files[name].replace(old,new,1)
        files[name]=text
        if originals.get(name)==text: state.pop(name,None)
        else: state[name]=dict(base=digest(json.dumps(originals.get(name))),text=text)
        save(index,json.dumps(state,ensure_ascii=False))
        detail='已修改独立副本 '+name
    elif action=='diff':
        require(not name or name in files,'未知文件')
        detail=''.join(patch(originals.get(n),files[n],n) for n in sorted(state) if not name or name==n) or '无改动'
    else:
        if 'sources' in p: detail=compile_cpp(files,p['sources'])
        else:
            require(name in files and name.endswith('.py'),'指定 Python 文件或 C++ sources')
            detail=python_test(work,revision(),files[name],p['test'],{n:s for n,s in files.items() if n.endswith('.py')},name)
    return 'revision='+revision()+'\n'+page(p,detail)

def patch(base,text,name):
    lines=difflib.unified_diff((base or '').splitlines(True),text.splitlines(True),
                               '/dev/null' if base is None else 'a/'+name,'b/'+name)
    return ''.join(line if line.endswith('\n') else line+'\n\\ No newline at end of file\n' for line in lines)

# SSH only carries short requests. An independent session owns the process group
# and holds a lease; losing the connection never cancels or resubmits a command.
import codecs, contextlib, pwd, selectors, uuid
ACTIVE=('starting','running','stopping')
SEGMENT=4*1024*1024

@contextlib.contextmanager
def job_lock(path):
    with (path/'lock').open('ab') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        yield

def save_state(path,state):
    (path/'new').write_text(json.dumps(state))
    os.replace(path/'new',path/'state')

def state_of(path):
    state=json.loads((path/'state').read_text())
    if state['status'] in ACTIVE:
        with (path/'lease').open('ab') as lease:
            try: fcntl.flock(lease,fcntl.LOCK_EX|fcntl.LOCK_NB)
            except BlockingIOError: pass
            else:
                state.update(status='interrupted',ended=int(time.time()))
                save_state(path,state)
    return state

def append_output(path,data):
    # Two rotating segments, with absolute byte positions across rotations.
    with job_lock(path):
        pos=(path/'log').stat().st_size
        if pos+len(data)>SEGMENT:
            base=int((path/'base').read_text()) if (path/'base').exists() else 0
            os.replace(path/'log',path/'previous')
            (path/'base').write_text(str(base+pos))
        with (path/'log').open('ab') as out: out.write(data)

def supervise(path,command,env):
    proc=subprocess.Popen(['/bin/sh','-c',command],stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,stderr=subprocess.STDOUT,env=env,start_new_session=True,umask=0o022)
    with job_lock(path):
        state=state_of(path)
        state.update(pid=proc.pid)
        if state['status']=='starting': state['status']='running'
        save_state(path,state)
    stopping=None
    with selectors.DefaultSelector() as events:
        events.register(proc.stdout,selectors.EVENT_READ)
        # Do not wait for EOF from unrelated descendants after the shell exits.
        drained=0
        while True:
            if stopping is None and (path/'stop').exists() and proc.poll() is None:
                stopping=time.monotonic()
                try: os.killpg(proc.pid,signal.SIGTERM)
                except ProcessLookupError: pass
            if stopping is not None and time.monotonic()-stopping>=3 and proc.returncode is None:
                try: os.killpg(proc.pid,signal.SIGKILL)
                except ProcessLookupError: pass
                except PermissionError:
                    # Darwin returns EPERM for a group containing only our zombie.
                    if proc.poll() is None: raise
            if stopping is None or time.monotonic()-stopping>=3: proc.poll()
            ready=events.select(.2 if proc.returncode is None else 0)
            if ready:
                data=os.read(proc.stdout.fileno(),65536)
                if data: append_output(path,data)
                else: events.unregister(proc.stdout)
            if proc.returncode is not None:
                drained+=1
                if not ready or drained>=64: break
    with job_lock(path):
        state=state_of(path)
        state.update(status='stopped' if stopping else 'finished',exit=proc.returncode,ended=int(time.time()))
        save_state(path,state)

def launch(path,p,state):
    account=pwd.getpwuid(os.getuid())
    env=dict(HOME=account.pw_dir,USER=account.pw_name,LOGNAME=account.pw_name,PYTHONUNBUFFERED='1',
             SHELL=account.pw_shell,LC_ALL='C.UTF-8',PATH=account.pw_dir+'/.local/bin:/usr/local/bin:/usr/bin:/bin:/usr/local/sbin:/usr/sbin:/sbin')
    (path/'log').touch()
    with (path/'lease').open('ab') as lease:
        fcntl.flock(lease,fcntl.LOCK_EX)
        save_state(path,state)
        signal.signal(signal.SIGHUP,signal.SIG_IGN)
        if os.fork(): return
        try:
            os.setsid()
            null=os.open(os.devnull,os.O_RDWR)
            for fd in (0,1,2): os.dup2(null,fd)
            os.closerange(3,lease.fileno())
            os.closerange(lease.fileno()+1,65536)
            supervise(path,p['command'],env)
        except BaseException as error:
            try:
                with job_lock(path):
                    state=state_of(path)
                    state.update(status='interrupted',error=type(error).__name__,ended=int(time.time()))
                    save_state(path,state)
            finally: os._exit(1)
        os._exit(0)

def read_log(path,state,offset,limit=32768):
    current=(path/'log').stat().st_size
    base=int((path/'base').read_text()) if (path/'base').exists() else 0
    first=base-((path/'previous').stat().st_size if base else 0)
    end=base+current
    start=max(first,end-16384) if offset is None else max(offset,first)
    require(start<=end,'日志位置超出范围，请从头读取')
    data=b''
    if start<base:
        with (path/'previous').open('rb') as f:
            f.seek(start-first)
            data=f.read(limit)
    with (path/'log').open('rb') as f:
        f.seek(max(0,start-base))
        data+=f.read(limit-len(data))
    decoder=codecs.getincrementaldecoder('utf8')('replace')
    text=decoder.decode(data,final=state['status'] not in ACTIVE and start+len(data)==end)
    state.update(output=text,offset=start,nextOffset=start+len(data)-len(decoder.getstate()[0]),
                 endOffset=end,truncated=start>(offset or 0))

def terminal(p):
    root=workspace(p,'jobs-'+digest(str(Path.cwd())))
    action=p['action']
    if action=='jobs':
        rows=[]
        for path in root.iterdir():
            if path.is_symlink() or not (path/'state').is_file(): continue
            with job_lock(path): s=state_of(path)
            rows.append({k:s[k] for k in ('job','label','status','started','owner','pid','exit') if k in s})
        rows.sort(key=lambda s:(s['status'] in ACTIVE,s['started']),reverse=True)
        start=p.get('offset',0)
        require(type(start)==int and start>=0,'任务列表偏移无效')
        return json.dumps(dict(jobs=rows[start:start+60],total=len(rows)),ensure_ascii=False)
    submit=action in ('exec','start')
    key=p.get('job',uuid.uuid4().hex if submit else '')
    require(re.fullmatch('[A-Za-z0-9_-]{1,64}',key),'请提供任务编号（1–64 位字母、数字、_ 或 -）')
    path=root/key
    actor=p['engine']
    label=p.get('label','')
    note=p.get('note','')
    offset=p.get('offset')
    delay=p.get('wait',0)
    require(len(label)<=80 and len(note)<=500,'任务名或交接说明太长')
    require((offset is None or type(offset)==int and offset>=0) and type(delay)==int and 0<=delay<=10,'日志参数无效')
    if submit:
        require(p['command'].strip() and '\0' not in p['command'],'需要有效命令')
        path.mkdir(mode=0o700,exist_ok=True)
    require(path.is_dir() and not path.is_symlink(),'找不到该任务')
    with job_lock(path):
        if submit and not (path/'state').exists():
            launch(path,p,dict(job=key,label=label,owner=actor,started=int(time.time()),history=[],
                               status='starting',fingerprint=digest(p['command'])))
        require((path/'state').exists(),'任务未创建')
        state=state_of(path)
        if submit: require(state['fingerprint']==digest(p['command']),'任务编号已用于其他命令')
        if action=='takeover' and (actor!=state['owner'] or note):
            entry=dict(previous=state['owner'],owner=actor,time=int(time.time()),note=note)
            state.update(owner=actor,history=state['history'][-9:]+[entry])
            save_state(path,state)
        if action=='stop' and state['status'] in ACTIVE:
            require(actor in ('Myteam',state['owner']),'先接管再停止')
            (path/'stop').touch()
            state.update(status='stopping')
            save_state(path,state)
    deadline=time.monotonic()+(3 if action=='exec' else delay)
    while True:
        with job_lock(path):
            state=state_of(path)
            state.pop('fingerprint',None)
            if action=='logs': read_log(path,state,offset)
            if action=='exec' and state['status']=='finished':
                read_log(path,state,0,65536)
                return ('cwd='+str(Path.cwd())+'\nexit='+str(state['exit'])+'\n'+state['output']+
                        ('\n完整日志请用 logs，job='+key if state['truncated'] or state['nextOffset']<state['endOffset'] else ''))
        if state['status'] not in ACTIVE or state.get('output') or time.monotonic()>=deadline: break
        time.sleep(.12)
    return json.dumps(state,ensure_ascii=False)


def live_file(root,name):
    require(name and not name.startswith('/') and not any(s in ('','.','..','.git') for s in name.split('/')),
            '请使用工程内相对文件路径')
    path=root/name
    require(path.resolve()==path and (not path.exists() or path.is_file()),'需要工程内普通文件')
    return path

def write_live(path,old,new,revision):
    require(old!=new and '\0' not in new,'请提供不同的替换文本')
    exists=path.exists()
    before=read(path) if exists else ''
    if revision:
        require(revision==digest(before),'文件已经变动，请重新 read')
    require((old or not before) and before.count(old)==1,'请提供唯一匹配的原文，新建文件用空 before')
    after=before.replace(old,new,1)
    path.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as tmp:
        scratch=Path(tmp.name)
        try:
            tmp.write(after.encode())
            tmp.flush()
            os.fsync(tmp.fileno())
            if exists:
                st=path.lstat()
                require(st.st_uid==os.getuid() and os.access(path,os.W_OK) and read(path)==before,
                        '文件权限或内容已变更，请重新读取')
                os.fchmod(tmp.fileno(),stat.S_IMODE(st.st_mode)&0o777)
                os.replace(scratch,path)
            else:
                os.link(scratch,path)
        finally:
            scratch.unlink(missing_ok=True)
    require(read(path)==after,'写入后文件发生变化，请重新 read 核对')
    return 'revision='+digest(after)+'\n已直接写入并回读 '+str(path)

def live(p):
    root=Path.cwd()
    require(git('rev-parse','--show-toplevel').decode().strip()==str(root),'请使用 Git 工程根目录')
    work=workspace(p,'live-'+digest(str(root)))
    action=p['action']
    name=p.get('path','')
    if action in ('read','edit'):
        path=live_file(root,name)
        if action=='edit':
            return write_live(path,p['before'],p['after'],p.get('revision'))
        text=read(path)
        return 'revision='+digest(text)+'\n'+page(p,text)
    if action=='draftDiff':
        return '以下是旧副本差异，不是现场修改\n'+project(dict(p,action='diff'))
    if action=='diff':
        if name: live_file(root,name)
        paths=[name] if name else []
        args=['--literal-pathspecs','diff','--no-ext-diff','--no-textconv','--no-color','HEAD','--',*paths]
        detail=git(*args).decode('utf8','replace')
        untracked=git('--literal-pathspecs','ls-files','--others','--exclude-standard','-z','--',*paths)
        if name and untracked: detail+=patch(None,read(root/name),name)
        elif untracked:
            detail+='\n'.join('?? '+os.fsdecode(n) for n in untracked.split(b'\0') if n)
        return page(p,detail or '工作区无差异')
    entries=git('ls-files','-z','--cached','--others','--exclude-standard')
    names=sorted(set(os.fsdecode(raw) for raw in entries.split(b'\0') if raw))
    if action=='tree': return page(p,'\n'.join(n for n in names if n.startswith(name)) or '无匹配文件')
    require(action=='test','未知工程操作')
    cpp='sources' in p
    modules={}
    for n in names:
        if not safe(n) or n.endswith('.py')==cpp: continue
        path=root/n
        if path.is_file() and path.resolve()==path and path.lstat().st_nlink==1:
            modules[n]=read(path)
    if cpp: return compile_cpp(modules,p['sources'])
    require(name in modules,'请指定 Python 文件')
    text=modules[name]
    require(not p.get('revision') or p['revision']==digest(text),'测试文件有变化，请重新 read')
    return python_test(work,digest(text)[:24],text,p['test'],modules,name)

def run():
    os.umask(0o077)
    p=json.load(sys.stdin)
    if not p["folder"] and p["terminal"]: p["folder"]=str(Path.cwd())
    require(Path.cwd()==Path(p['folder']),'授权工程路径不匹配')
    if p['action'] in ('exec','start','jobs','logs','takeover','stop'):
        require(p.get('terminal') and p.get('direct'),'未授权 SSH 终端')
        return terminal(p)
    if p.get('direct'): return live(p)
    if p.get('projectMode'): return project(p)
    src=Path.cwd()/p['file']
    require(Path.cwd()==Path(p['folder']) and src.resolve()==src and src.is_file(),'工程或授权文件无效，不能使用符号链接')
    base=read(src)
    work=workspace(p,digest(str(src)+chr(0)+base))
    target=work/'candidate.py'
    if not target.exists(): save(target,base)
    text=read(target)
    action=p['action']
    def revision():
        return digest(str(work)+chr(0)+text)[:24]
    if action in ('edit','test'):
        require(p['revision']==revision(),'副本或原件版本变化，请重新 read')
    if action=='edit':
        old=p['before']
        require(old and text.count(old)==1 and old!=p['after'],'原文必须唯一且改动不能为空')
        text=text.replace(old,p['after'],1)
        save(target,text)
        detail='已更新独立副本'
    elif action=='test':
        detail=python_test(work,revision(),text,p['test'],{},p['file'])
    elif action=='diff':
        detail=patch(base,text,p['file']) or '无改动'
    else:
        detail=text
    return f"{target}\nrevision={revision()}\nbase={digest(base)}\n{page(p,detail)}"

try:
    report=json.dumps(dict(report=run()),ensure_ascii=False)
    require(len(report.encode())<500000,'输出超长，请缩小差异')
    print(report)
except ValueError as e:
    print(json.dumps(dict(error='invalid',report=str(e)[:3500])))
except Exception as e:
    print(json.dumps(dict(error='failed',report='远端开发失败 '+type(e).__name__)))
"""#
}
