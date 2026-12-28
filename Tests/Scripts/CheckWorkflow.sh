#!/usr/bin/env bash
# Exercise the shell gates without a window, model, or developer database.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/myteam-check-test.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
export MYTEAM_PERF_APP="$PWD/fake-app" trace="$PWD/trace"
sqlite3 'team copy.sqlite3' 'CREATE TABLE events(n); INSERT INTO events VALUES(1);'
cat > "$MYTEAM_PERF_APP" <<'APP'
#!/usr/bin/env bash
set -euo pipefail
[[ "$MYTEAM_PERF_GATE" == 1 && $(sqlite3 "$2" 'SELECT count(*) FROM events;') == 1 ]]
echo "$2" >> "$trace"
sqlite3 "$2" 'DELETE FROM events;'
case "$1" in
  --render-replies)
    if [[ "$fault" != missing ]]; then echo "PASS: 3 reply samples, 3 rounds"; fi ;;
  --render-pages)
    [[ "$MYTEAM_PERF_SEED" == 0 ]]
    if [[ "$fault" == missing && -n ${MYTEAM_SIMPLE:-} ]]; then exit 0; fi
    echo "scenarios=39 rounds=6 slow=0"
    if [[ "$fault" == crash && -z ${MYTEAM_SIMPLE:-} ]]; then exit 1; fi ;;
  --render-stress)
    count=0
    if [[ "$fault" == slow ]]; then count=1; fi
    echo "PASS: 587 messages, slowest step 103 ms of work (filter 0), $count over 250 ms" ;;
  *) exit 2 ;;
esac
APP
chmod +x "$MYTEAM_PERF_APP"

check() {
  export fault=$1
  local expected=$2 calls=$3 result=0
  shift 3
  : > "$trace"
  bash "$root/scripts/$1" "$2" --database 'team copy.sqlite3' > output 2>&1 || result=$?
  if [[ "$result" != "$expected" || $(sort -u "$trace" | awk 'END {print NR}') != "$calls" ]]; then
    cat output >&2
    echo "unexpected result for $fault" >&2
    exit 1
  fi
  while IFS= read -r db; do [[ ! -e "$db" ]]; done < "$trace"
  [[ $(sqlite3 'team copy.sqlite3' 'SELECT count(*) FROM events;') == 1 ]]
}
check ok      0 2 check.sh --performance
check ok      0 1 check-performance.sh --replies
check missing 1 1 check-performance.sh --replies
check missing 1 2 check.sh --performance
check crash   1 2 check-performance.sh --stress
check slow    1 3 check-performance.sh --stress
check ok      0 3 check-performance.sh --stress
bash "$root/scripts/check.sh" --list | grep -q -- --all
if bash "$root/scripts/check.sh" --unknown >/dev/null 2>&1; then exit 1; fi
# Check the public --all entry point without touching an existing build.
mkdir -p scripts .build/debug bin Tests/Scripts Sources/MyteamNavigation Sources/MyteamApp/Application
cp "$root/scripts/check.sh" "$root/scripts/check-performance.sh" scripts/
cp "$root/Tests/Scripts/CheckArchitecture.sh" Tests/Scripts/
echo 'import Foundation' > Sources/MyteamNavigation/Routes.swift
printf '#!/bin/bash\nexit 0\n' > bin/swift
printf '#!/bin/bash\necho PASS\n' > .build/debug/Myteam
cp .build/debug/Myteam .build/debug/MyteamSmokeTests
chmod +x bin/swift .build/debug/Myteam*
root=$PWD
export PATH="$PWD/bin:$PATH"
check ok 0 3 check.sh --all
check slow 1 3 check.sh --all
echo '@preconcurrency import SwiftUI' > Sources/MyteamNavigation/Routes.swift
echo 'import SQLite3' > Sources/MyteamApp/Panel.swift
mkdir -p Sources/MyteamChat Sources/MyteamEmployees Sources/MyteamExecution
echo 'import MyteamEmployees' > Sources/MyteamChat/Composer.swift
echo 'import MyteamSQLite' > Sources/MyteamEmployees/Directory.swift
echo 'import AppKit' > Sources/MyteamExecution/Engine.swift
mkdir -p Sources/MyteamProjects Sources/MyteamRoutines Sources/MyteamOperations Sources/MyteamFixtures
echo 'import MyteamRoutines' > Sources/MyteamProjects/Workflow.swift
echo 'import MyteamProjects' > Sources/MyteamRoutines/Timer.swift
echo 'import MyteamChat' > Sources/MyteamOperations/Ledger.swift
echo 'import MyteamExecution' > Sources/MyteamFixtures/Sample.swift
echo 'import MyteamFixtures' > Sources/MyteamApp/Shipping.swift
for feature in Conversations Migration Skills Devices Settings Video Assets Channels Accounts Publishing; do
  mkdir -p "Sources/Myteam$feature"
  echo 'import MyteamApp' > "Sources/Myteam$feature/Forbidden.swift"
done
echo 'import AppKit' > Sources/MyteamApp/Application/AppStore.swift
if bash scripts/check.sh --quick > output 2>&1; then exit 1; fi
for feature in Conversations Migration Skills Devices Settings Video Assets Channels Accounts Publishing; do
  grep -q "Myteam$feature/Forbidden.swift:1: unexpected dependency on MyteamApp" output
done
grep -q 'AppStore.swift:1: unexpected dependency on AppKit' output
grep -q 'unexpected dependency on SwiftUI' output
grep -q 'unexpected dependency on SQLite3' output
grep -q 'unexpected dependency on MyteamEmployees' output
grep -q 'unexpected dependency on MyteamSQLite' output
grep -q 'unexpected dependency on AppKit' output
for module in MyteamProjects MyteamRoutines MyteamChat MyteamExecution MyteamFixtures; do
  grep -q "unexpected dependency on $module" output
done
echo 'PASS: check modes, missing metrics, process failure, slow steps, source isolation and cleanup'
