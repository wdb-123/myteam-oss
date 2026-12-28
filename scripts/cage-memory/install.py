"""Install one local, project-scoped Cage adapter. No ports or database mounts."""
import argparse
import base64
import runpy
import hashlib
import json
import os
from pathlib import Path
import plistlib
import secrets
import subprocess
import time

parser = argparse.ArgumentParser()
parser.add_argument('project', type=Path)
parser.add_argument('account_config', help="Cage guest CLAUDE_CONFIG_DIR")
parser.add_argument('--remove', action='store_true')
options = parser.parse_args()
os.umask(0o077)
project = options.project.resolve(strict=True)
home = Path.home()
if not (project / ".git").is_dir() or project in (home, Path("/")):
    raise SystemExit("Choose a specific shared Git project")
root = home / "Library/Application Support/Myteam"
program = root / "bin/myteam-memory"
database = root / "team.sqlite3"
cage = runpy.run_path(str(Path(__file__).with_name("runtime.py")))["verified_cli"](home)
tag = hashlib.sha256(str(project).encode()).hexdigest()[:12]
label = "local.myteam.cage-memory." + tag
folder = root / "CageMemory" / tag
plist = home / "Library/LaunchAgents" / (label + ".plist")
scope = "gui/" + str(os.getuid())
report = json.loads(subprocess.check_output([cage,"agent","doctor"], cwd="/private/tmp", timeout=20))
if str(project) not in report["data"].get("environment", {}).get("projects", []):
    raise SystemExit("Share this checkout in Cage first")
source = Path(__file__).with_name("bridge.py").read_bytes()
compile(source, "bridge.py", "exec")

# Use Claude's own local MCP configuration writer. No token is put in arguments.
guest = r'''
import os,json,subprocess,sys,base64
from pathlib import Path
os.umask(0o077)
config=Path(sys.argv[1]).resolve(strict=True)
if not config.is_relative_to(Path.home()/".local/share/workbench/claude-accounts") or config.name!="config":
    raise SystemExit("Expected an existing Cage Claude account")
os.environ["CLAUDE_CONFIG_DIR"]=str(config)
data=json.load(sys.stdin)
assert os.getcwd()==data["project"]
folder=Path.home()/".local/share/myteam-mcp"/sys.argv[2]
target=folder/"bridge.py"
command=["/usr/bin/python3","-I",str(target),"guest"]
def registered():
    settings=json.loads((config/".claude.json").read_text())
    return settings.get("projects",{}).get(os.getcwd(),{}).get("mcpServers",{}).get("myteam")
existing=registered()
if existing and [existing.get("command")]+existing.get("args",[])!=command:
    raise SystemExit("Preserving existing myteam server")
cli=str(Path.home()/".local/bin/claude")
if data.get("remove"):
    if existing:
        subprocess.run([cli,"mcp","remove","--scope","local","myteam"],check=True)
    for name in ["bridge.py","config.json","notice.key"]:
        (folder/name).unlink(missing_ok=True)
    if folder.exists(): folder.rmdir()
else:
    folder.mkdir(mode=0o700,parents=True,exist_ok=True)
    for name,content in data["files"].items():
        assert name in ("bridge.py","config.json","notice.key")
        tmp=folder/(name+".new")
        with tmp.open("xb") as f: f.write(base64.b64decode(content))
        tmp.replace(folder/name)
    if not existing:
        subprocess.run([cli,"mcp","add","--scope","local","myteam","--"]+command,check=True)
    assert registered()
    print("Claude local MCP registered")
'''

def configure(data):
    data["project"] = str(project)
    subprocess.run([cage, "run", "--workdir", project, "/usr/bin/python3", "-I", "-c",
                    guest, options.account_config, tag], input=json.dumps(data).encode()+b"\n", check=True, timeout=60)

def stop():
    if subprocess.run(["launchctl","print",scope+"/"+label], stdout=subprocess.DEVNULL,
                      stderr=subprocess.DEVNULL).returncode == 0:
        subprocess.run(["launchctl","bootout",scope+"/"+label],check=True)

if options.remove:
    configure({"remove": True})
    stop()
    plist.unlink(missing_ok=True)
    for name in ["config.json", "notice.key", "bridge.py", "error.log"]:
        (folder / name).unlink(missing_ok=True)
    if folder.exists(): folder.rmdir()
    box = project / ".myteam-cage-requests"
    if box.is_dir() and not any(box.iterdir()): box.rmdir()
    raise SystemExit(0)

if not program.is_file() or not database.is_file():
    raise SystemExit("Open Myteam first")
folder.mkdir(mode=0o700, parents=True, exist_ok=True)
key = folder / "notice.key"
if not key.exists():
    with key.open("xb") as f: f.write(secrets.token_bytes(32))
cfg = {"project": str(project), "database": str(database), "program": str(program), "cage": str(cage)}
account = Path(options.account_config)
if len(account.parts) != 9 or account.parts[1] != "home" or account.parts[3:7] != (
        ".local", "share", "workbench", "claude-accounts") or account.name != "config":
    raise SystemExit("Expected Cage guest account path")
cfg["guest"] = str(account.parents[5])
# Restrict conversation history to Myteam's records. Never scan raw private
# sessions or accounts of unrelated programs in the Mac user's home.
cfg["home"] = str(folder / "empty-home")
invoke = runpy.run_path(str(Path(__file__).with_name("bridge.py")))["invoke"]
manifest = {"project": str(project)}
for method in ("initialize", "tools/list"):
    manifest[method] = invoke({"method": method, "id": 1}, cfg)["result"]
service = {"Label": label, "ProgramArguments": ["/usr/bin/python3", "-I", str(folder/"bridge.py"), "host"],
           "WorkingDirectory": str(folder), "RunAtLoad": True, "KeepAlive": True, "ThrottleInterval": 15,
           "StandardErrorPath": str(folder / "error.log")}
stop()
for path, content in [(folder/"bridge.py",source), (folder/"config.json",json.dumps(cfg).encode()),
                      (plist,plistlib.dumps(service))]:
    tmp = path.with_suffix(".new")
    with tmp.open("xb") as f: f.write(content)
    tmp.replace(path)
# launchctl bootout may return before the previous process has left the domain.
for attempt in range(6):
    result = subprocess.run(["launchctl","bootstrap",scope,plist], capture_output=True)
    if result.returncode == 0:
        break
    if result.returncode != 5 or attempt == 5:
        raise SystemExit(result.stderr.decode(errors="replace"))
    time.sleep(0.5)
files = {"bridge.py":source,"notice.key":key.read_bytes(),
         "config.json":json.dumps(manifest).encode()}
configure({"files":{k:base64.b64encode(v).decode() for k,v in files.items()}})
print(label, "installed")
