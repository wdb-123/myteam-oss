#!/bin/bash
# Use the Apple account already signed into Xcode. Do not store team or device IDs.
set -euo pipefail
cd "$(dirname "$0")/.."
: "$DEVELOPMENT_TEAM" "$PHONE_BUNDLE_ID"
mkdir -p .build
tmp=$(mktemp -d "$PWD/.build/ios.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
xcrun devicectl list devices --json-output "$tmp/list.json" >/dev/null
udid=$(python3 - "$tmp/list.json" <<'PY'
import json,sys
devices=json.load(open(sys.argv[1]))['result']['devices']
phones=[d for d in devices if d['hardwareProperties']['deviceType']=='iPhone'
        and d['connectionProperties'].get('transportType')=='wired'
        and d['connectionProperties'].get('pairingState')=='paired']
if len(phones)!=1:sys.exit("请用数据线连接一台已信任的 iPhone 并解锁。")
print(phones[0]['hardwareProperties']['udid'])
PY
)
xcodebuild -project iPhone/MyteamPhone.xcodeproj -scheme MyteamPhone -configuration Debug \
    -sdk iphoneos -derivedDataPath "$tmp/build" -destination "platform=iOS,id=$udid" \
    DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" PRODUCT_BUNDLE_IDENTIFIER="$PHONE_BUNDLE_ID" \
    CODE_SIGN_STYLE=Automatic -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
    build > "$tmp/build.log" 2>&1 || { grep -Ei 'error:|failed|provisioning profile' "$tmp/build.log" | cut -c1-240 | tail -12; exit 1; }
app="$tmp/build/Build/Products/Debug-iphoneos/MyteamPhone.app"
codesign --verify --deep --strict "$app"
security cms -D -i "$app/embedded.mobileprovision" | python3 -c 'import sys,plistlib; print("签名有效期至",plistlib.loads(sys.stdin.buffer.read())["ExpirationDate"],"UTC")'
xcrun devicectl device install app --device "$udid" "$app" --timeout 90 > "$tmp/install.log" || { tail -5 "$tmp/install.log"; exit 1; }
# Only a device readback is evidence of what was installed. Keep one compact
# receipt for every local agent, even when the subsequent launch is blocked.
xcrun devicectl device info apps --device "$udid" --bundle-id "$PHONE_BUNDLE_ID" --timeout 20 --json-output "$tmp/apps.json" >/dev/null
python3 - "$tmp/apps.json" "$PHONE_BUNDLE_ID" "$app/Info.plist" <<'PY'
import json, os, plistlib, sys, tempfile, time
from pathlib import Path
apps = json.loads(Path(sys.argv[1]).read_text())["result"]["apps"]
found = [app for app in apps if app.get("bundleIdentifier") == sys.argv[2]]
expected = plistlib.loads(Path(sys.argv[3]).read_bytes())
if len(found) != 1 or (found[0].get("version"), found[0].get("bundleVersion")) != (
        expected["CFBundleShortVersionString"], expected["CFBundleVersion"]):
    sys.exit("设备返回的 Myteam 版本与安装包不一致，请重新核验。")
entry = dict(version=found[0]["version"], build=found[0]["bundleVersion"], checked=time.time())
print("iPhone 实装 Myteam", entry["version"], entry["build"])
folder = Path.home() / "Library/Application Support/Myteam"
if (folder / "team.sqlite3").is_file():
    try:
        with tempfile.NamedTemporaryFile(dir=folder, mode="w", delete=False) as f:
            json.dump(entry, f)
        os.replace(f.name, folder / "iphone-install.json")
    except OSError:
        print("手机安装已核验，但共享安装记忆写入失败。", file=sys.stderr)
    finally:
        if "f" in locals():
            Path(f.name).unlink(missing_ok=True)
PY
xcrun devicectl device process launch --device "$udid" "$PHONE_BUNDLE_ID" --timeout 30
