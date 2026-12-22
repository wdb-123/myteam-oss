"""Offline integration check. Requires the pinned SAU installation, never a login."""
import json
from pathlib import Path
import subprocess
import textwrap

repo = Path(__file__).resolve().parents[2]
swift = (repo / "Sources/MyteamCore/ChannelSession.swift").read_text()
body = textwrap.dedent(swift.split('#"""')[1].split('"""#')[0])
root = Path.home() / "Library/Application Support/Myteam/Connectors/sau-ea113097"
fake = {"cookies": [{"name": "unit", "value": "dummy"}], "origins": []}

# Test the exact Swift bridge against the installed parser. Replace network I/O
# before dispatch. Fail closed if the script structure ever changes.
mock = """
async def fake_state(self, **kw):
    assert 'path' not in kw
    return {"cookies": [{"name": "unit", "value": "dummy"}], "origins": []}

async def fake_open(self, *args, **kw):
    assert isinstance(kw['storage_state'], dict)
    return kw['storage_state']

async def fake_dispatch(args):
    marker = paths.resolve_account_file(args.platform, args.account)
    assert marker.parent.parent != Path.cwd() and marker.parent.name == 'cookies'
    if args.action == 'login':
        assert not marker.exists()
        await BrowserContext.storage_state(None, path=str(marker))
    assert marker.stat().st_size == 0
    data = await Browser.new_context(None, storage_state=str(marker))
    assert data['cookies'][0]['value'] == 'dummy'
    return 0

original_open, original_state = fake_open, fake_state
sau_cli.dispatch = fake_dispatch
"""
entry = "with tempfile.TemporaryDirectory(prefix='myteam-sau-')"
if body.count(entry) != 1:
    raise SystemExit("Bridge changed, inspect mock injection point first")
body = body.replace(entry, mock + "\n" + entry)

for site in ("xiaohongshu", "tencent"):
    for action in ("login", "check"):
        cmd = [str(root / "venv/bin/python"), "-I", "-c", body, site, action, "--account", "unit_test"]
        if action == "login":
            cmd.append("--headed")
        data = json.dumps(None if action == "login" else fake)
        result = subprocess.run(cmd, cwd=root / "source", input=data, capture_output=True, text=True, timeout=15)
        assert result.returncode == 0, (site, action, result.returncode)
        if action == "login":
            assert json.loads(result.stdout) == fake
        else:
            assert not result.stdout
        print(site, action, "mock pipe PASS")
