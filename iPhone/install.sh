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
xcrun devicectl device info apps --device "$udid" --bundle-id "$PHONE_BUNDLE_ID" | grep -F "$PHONE_BUNDLE_ID"
xcrun devicectl device process launch --device "$udid" "$PHONE_BUNDLE_ID" --timeout 30
