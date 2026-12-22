#!/usr/bin/env bash
# Only retire verified, idle legacy releases after the unified app is installed.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
source "$root/scripts/app-bundle.sh"
[[ -x /usr/bin/trash && ! -L "$root/dist" ]] || exit 0
app="$root/dist/Myteam.app"
verify_release "$app"
build=$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")
[[ "$build" =~ ^[0-9]+$ ]]
for old in "$root"/dist/Myteam-*.app; do
  [[ -d "$old" && ! -L "$old" ]] || continue
  plist="$old/Contents/Info.plist"
  version=$(plutil -extract CFBundleShortVersionString raw "$plist" 2>/dev/null) || continue
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
  name=${old##*/}
  [[ "$name" == "Myteam-$version.app" || "$name" == "Myteam-$version-"*.app ]] || continue
  [[ "$name" =~ ^Myteam-[0-9.]+(-[a-zA-Z0-9_-]+)?\.app$ ]] || continue
  old_build=$(plutil -extract CFBundleVersion raw "$plist") || continue
  [[ "$old_build" =~ ^[0-9]+(\.[0-9]+)*$ ]] || continue
  (( 10#${old_build%%.*} < 10#$build )) || continue
  verify_myteam "$old" 2>/dev/null && bundle_idle "$old" || continue
  /usr/bin/trash "$old" || echo "Kept $old" >&2
done
