#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
configuration=${1:-release}
if [[ "$configuration" != debug && "$configuration" != release ]]; then
  echo 'Usage: bash scripts/build-app.sh [release|debug]' >&2
  exit 2
fi
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$root/.build/clang-cache}"
export SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$CLANG_MODULE_CACHE_PATH}"
# Hosted Intel runners can build the Apple Silicon download with the macOS SDK.
build=(swift build --package-path "$root" -c "$configuration")
if [[ "${MYTEAM_RELEASE_ARM64:-0}" == 1 && "$configuration" == release ]]; then
  build+=(--arch arm64)
  "${build[@]}" --product Myteam
  "${build[@]}" --product myteam-memory
else
  "${build[@]}"
fi
bin=$("${build[@]}" --show-bin-path)
# CI 把性能检查作为单独一步运行（MYTEAM_SKIP_PERF=1），本机发布仍然必跑
if [[ "$configuration" == release && "${MYTEAM_SKIP_PERF:-}" != 1 ]]; then
  # The same committed source tree already passed the navigation gate: reuse that result.
  if tree=$(bash "$root/scripts/perf-stamp.sh" tree) && [[ "$(cat "$(bash "$root/scripts/perf-stamp.sh" path)" 2>/dev/null)" == "$tree" ]]; then
    echo "[x] 切换性能：这份代码 (${tree:0:10}) 已通过，沿用结果"
  else
    MYTEAM_PERF_APP="$bin/Myteam" bash "$root/scripts/check-performance.sh"
    if tree=$(bash "$root/scripts/perf-stamp.sh" tree); then echo "$tree" >"$(bash "$root/scripts/perf-stamp.sh" path)"; fi
  fi
fi
stage=$(mktemp -d "$root/.build/package.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Myteam.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/Myteam" "$app/Contents/MacOS/Myteam"
install -m 755 "$bin/myteam-memory" "$app/Contents/MacOS/myteam-memory"
install -m 644 "$root/Support/Info.plist" "$app/Contents/Info.plist"
install -m 644 "$root/Support/Myteam.icns" "$app/Contents/Resources/Myteam.icns"
python3 "$root/Tests/Scripts/CheckGuide.py"
install -m 644 "$root/website/guide.html" "$app/Contents/Resources/guide.html"
install -m 644 "$root/website/agent.txt" "$app/Contents/Resources/agent.txt"
mkdir -p "$app/Contents/Resources/guide-assets"
install -m 644 "$root"/website/guide-assets/* "$app/Contents/Resources/guide-assets/"
mkdir -p "$app/Contents/Resources/cage-memory"
install -m 644 "$root"/scripts/cage-memory/{runtime,managed,bridge}.py "$app/Contents/Resources/cage-memory/"
if [[ "$configuration" == release ]]; then
  # Keep dSYMs and the unstripped executables in .build, never in a download.
  for executable in Myteam myteam-memory; do
    file="$app/Contents/MacOS/$executable"
    /usr/bin/strip -S "$file"
    if LC_ALL=C grep -aFq -e "$root/" -e "$HOME/" "$file"; then
      echo "发布包仍含本机构建路径：$executable" >&2
      exit 1
    fi
  done
fi
# A SwiftPM incremental build can retain resources removed from Package.swift.
# Copy only the bundle entries that still have a source in this checkout.
resources="$app/Contents/Resources/Myteam_MyteamApp.bundle"
mkdir -p "$resources"
for entry in "$root"/Sources/MyteamApp/Resources/*; do
  name=${entry##*/}
  ditto "$bin/Myteam_MyteamApp.bundle/$name" "$resources/$name"
done
# The login keychain ties each item to its creator's partition: teamid:<Team ID> for code signed by an
# Apple-issued certificate, but cdhash:<hash> for ad-hoc or self-signed code, and that hash changes with
# every build. Then the account and phone pairing can't be read silently after an update, and phones
# stay offline until someone clicks 恢复手机连接. So prefer a valid Developer ID or Apple Development
# identity (any free Apple account in Xcode has one). Next comes the local certificate from
# scripts/signing-identity.sh, which keeps privacy permissions but not keychain access. CI and other
# Macs fall back to ad-hoc. MYTEAM_SIGN_IDENTITY overrides all of this.
identity=${MYTEAM_SIGN_IDENTITY:-}
if [[ -z "$identity" ]]; then
  identities=$(security find-identity -v -p codesigning 2>/dev/null || true)
  for kind in "Developer ID Application" "Apple Development"; do
    identity=$(awk -v kind="\"$kind: " 'index($0, kind) { print $2; exit }' <<< "$identities")
    [[ -n "$identity" ]] && break
  done
fi
if [[ -z "$identity" ]] && security find-certificate -c "Myteam Local Signing" >/dev/null 2>&1; then
  identity="Myteam Local Signing"
fi
echo "签名：${identity:-ad-hoc}" >&2
codesign --force --sign "${identity:--}" "$app/Contents/MacOS/myteam-memory"
codesign --force --sign "${identity:--}" "$app"
codesign --verify --deep --strict "$app"

if [[ "$configuration" == release ]]; then
  bash "$root/scripts/install-app.sh" "$app"
  # 本机验证时保留官网现有的下载包和发布信息。
  if [[ "${MYTEAM_LOCAL_ONLY:-0}" == 1 ]]; then exit 0; fi
  # Never report success if the download manifest could not be regenerated.
  bash "$root/scripts/publish-site.sh" "$root/dist/Myteam.app" >&2
else
  debug="$root/.build/Myteam-debug.app"
  source "$root/scripts/app-bundle.sh"
  mode=create
  if [[ -e "$debug" || -L "$debug" ]]; then
    verify_myteam "$debug" && bundle_idle "$debug" || exit 1
    mode=swap
  fi
  exchange_bundle "$app" "$debug" "$mode"
  echo "$debug"
fi
