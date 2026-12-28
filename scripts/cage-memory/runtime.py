"""Match CageRuntime.locate and verifiedApp. Never resolve a guest tool on PATH."""
from pathlib import Path
import subprocess


def verified_cli(home, applications=Path("/Applications")):
    for base in (applications, home / "Applications", home / "Library/Application Support/Myteam/Tools"):
        app = base / "Cage.app"
        if not app.exists():
            continue
        cli = app / "Contents/Resources/cage"
        for target, identifier in ((app, "io.github.lee-xeo.claude-cage"), (cli, "cage")):
            requirement = f'identifier "{identifier}" and anchor apple generic and certificate leaf[subject.OU] = "WBR2J2NFHN"'
            result = subprocess.run(["/usr/bin/codesign", "--verify", "-R=" + requirement, str(target)],
                                    capture_output=True, timeout=30)
            if result.returncode:
                raise SystemExit(f"无法验证 Cage 签名，请检查官方完整安装包：{target}")
        return cli
    raise SystemExit("请先将官方 Cage.app 安装到「应用程序」并启动环境。")
