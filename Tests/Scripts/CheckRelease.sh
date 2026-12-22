#!/usr/bin/env bash
# Test the actual installer and migration without touching any real app or Trash.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/myteam-release.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
mkdir -p scripts Support dist bin removed .build
cp "$root/Support/Info.plist" Support/
for script in app-bundle install-app retire-apps; do
  sed 's|/usr/bin/trash|trash-test|g' "$root/scripts/$script.sh" > "scripts/$script.sh"
done
export PATH="$PWD/bin:$PATH"
printf '#!/bin/bash\nmv "$1" removed/\n' > trash-test
ln -s ../trash-test bin/trash-test
printf '#!/bin/bash\n[[ ! -e "${!#}/invalid" ]]\n' > bin/codesign
cat > bin/ps <<'SH'
#!/bin/bash
if [[ $1 == -p ]]; then echo "${HOLDER:-unknown}"; else echo "${RUNNING:-idle}"; fi
SH
cat > bin/lsof <<'SH'
#!/bin/bash
if [[ -n ${HOLDER:-} ]]; then
  file=${!#}
  printf 'p717\nctccd\nf5\na%s\nn%s/Contents/MacOS/Myteam\n' "${ACCESS:-r}" "${file%/Contents/MacOS/Myteam}"
  if [[ $2 == +D ]]; then exit 1; fi
else
  [[ -f "${!#}/busy" ]]
fi
SH
chmod +x trash-test bin/{codesign,ps,lsof}
bundle() {
  local app=$1 plist="$1/Contents/Info.plist"
  mkdir -p "$app/Contents/MacOS"
  cp Support/Info.plist "$plist"
  plutil -replace CFBundleVersion -string "$2" "$plist"
  if [[ $# == 3 ]]; then plutil -replace CFBundleShortVersionString -string "$3" "$plist"; fi
  touch "$app/Contents/MacOS/Myteam"
  chmod +x "$app/Contents/MacOS/Myteam"
}
build=$(plutil -extract CFBundleVersion raw Support/Info.plist)
bundle next.app "$build"
bundle dist/Myteam-0.1.0.app 1 0.1.0
bundle dist/Myteam-0.1.1-index.app 2.3 0.1.1
for kind in busy running invalid newer other; do bundle "dist/Myteam-0.1.2-$kind.app" 3 0.1.2; done
touch dist/Myteam-0.1.2-busy.app/busy dist/Myteam-0.1.2-invalid.app/invalid
plutil -replace CFBundleVersion -string "$((build+1))" dist/Myteam-0.1.2-newer.app/Contents/Info.plist
plutil -replace CFBundleIdentifier -string other dist/Myteam-0.1.2-other.app/Contents/Info.plist
ln -s ../next.app dist/Myteam-0.1.2-link.app
export RUNNING="$(pwd -P)/dist/Myteam-0.1.2-running.app/Contents/MacOS/Myteam"
install_next() { bash scripts/install-app.sh next.app; }
install_next
[[ -d dist/Myteam.app && -d removed/Myteam-0.1.0.app && -d removed/Myteam-0.1.1-index.app ]]
for kind in busy running invalid newer other link; do [[ -d "dist/Myteam-0.1.2-$kind.app" ]]; done
touch dist/Myteam.app/marker
if RUNNING="$(pwd -P)/dist/Myteam.app/Contents/MacOS/Myteam" install_next 2>/dev/null; then exit 1; fi
touch next.app/invalid
if install_next 2>/dev/null; then exit 1; fi
rm next.app/invalid
[[ -f dist/Myteam.app/marker ]]
if HOLDER=/tmp/tccd install_next 2>/dev/null; then exit 1; fi
holder=/System/Library/PrivateFrameworks/TCC.framework/Support/tccd
if HOLDER="$holder" ACCESS=w install_next 2>/dev/null; then exit 1; fi
if HOLDER="$holder" RUNNING="$(pwd -P)/dist/Myteam.app/Contents/MacOS/Myteam" install_next 2>/dev/null; then exit 1; fi
[[ -f dist/Myteam.app/marker ]]
HOLDER="$holder" install_next
[[ ! -e dist/Myteam.app/marker && -f removed/Myteam.app/marker ]]
echo 'PASS: single release, atomic update, legacy variants and guarded cleanup'
