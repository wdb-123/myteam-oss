#!/usr/bin/env bash
# Publish a complete, verified bundle at a single stable path on macOS.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
source "$root/scripts/app-bundle.sh"
[[ $# == 1 && ! -L "$root/dist" ]] || exit 2
verify_release "$1" || { echo '应用签名、标识或版本不匹配。' >&2; exit 1; }
mkdir -p "$root/dist"
app="$root/dist/Myteam.app"
stage=$(mktemp -d "$root/dist/.install.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto "$1" "$stage/Myteam.app"
verify_release "$stage/Myteam.app"
[[ ! -L "$app" ]] || exit 1
mode=create
if [[ -e "$app" ]]; then
  verify_myteam "$app" || { echo '已有应用无法验证，保留原包。' >&2; exit 1; }
  old=$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")
  new=$(plutil -extract CFBundleVersion raw "$stage/Myteam.app/Contents/Info.plist")
  [[ "$old" =~ ^[0-9]+$ && "$new" =~ ^[0-9]+$ ]] && (( 10#$old <= 10#$new )) ||
    { echo '构建号无效或低于已安装版本。' >&2; exit 1; }
  bundle_replaceable "$app" || { echo '请等 Myteam 任务完成并正常退出后再更新。' >&2; exit 1; }
  mode=swap
fi
exchange_bundle "$stage/Myteam.app" "$app" "$mode"
if [[ "$mode" == swap && -x /usr/bin/trash ]]; then
  trap - EXIT
  /usr/bin/trash "$stage/Myteam.app" && rmdir "$stage" || echo "上次发布保留在 $stage" >&2
fi
bash "$root/scripts/retire-apps.sh"
echo "$app"
