#!/usr/bin/env bash
# Run serially on a logged-in Mac. Every run gets its own database.
set -euo pipefail
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
stress=0
replies=0
if [[ ${1:-} == --stress ]]; then stress=1; shift; fi
if [[ ${1:-} == --replies ]]; then replies=1; shift; fi
source_db=
if [[ $# -eq 2 && $1 == --database && -f $2 ]]; then
  source_db=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")
elif [[ $# -ne 0 || $replies == 1 ]]; then
  echo "Usage: bash scripts/check-performance.sh [--stress] [--database path/to/team.sqlite3] or --replies --database path/to/team.sqlite3" >&2
  exit 2
fi
app=${MYTEAM_PERF_APP:-}
if [[ -z "$app" ]]; then
  swift build --package-path "$root" -c release --product Myteam
  app=$(swift build --package-path "$root" -c release --show-bin-path)/Myteam
fi
[[ -x "$app" ]] || { echo "Missing executable: $app" >&2; exit 2; }
tmp=$(mktemp -d "${TMPDIR:-/tmp}/myteam-navigation.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
export MYTEAM_PROMPT_LEDGER="$tmp/prompts"
export MYTEAM_PERF_GATE=1 MYTEAM_PERF_SEED=1
if [[ -n "$source_db" ]]; then
  if ! (cd "$tmp" && sqlite3 -readonly "$source_db" '.backup snapshot.sqlite3') 2>"$tmp/backup-error"; then
    # macOS SQLite cannot open some offline WAL backups read-only without
    # sidecars. Only accept an unchanged, standalone file in this case.
    standalone() {
      [[ ! -e "$source_db-wal" && ! -e "$source_db-shm" && ! -e "$source_db-journal" ]]
    }
    if ! standalone || ! cp "$source_db" "$tmp/offline.sqlite3" ||
       ! cmp -s "$source_db" "$tmp/offline.sqlite3" || ! standalone ||
       [[ $(sqlite3 "$tmp/offline.sqlite3" 'PRAGMA quick_check;') != ok ]]; then
      cat "$tmp/backup-error" >&2
      exit 2
    fi
    mv "$tmp/offline.sqlite3" "$tmp/snapshot.sqlite3"
  fi
  export MYTEAM_PERF_SEED=0
fi
if (( replies )); then
  cp "$tmp/snapshot.sqlite3" "$tmp/replies.sqlite3"
  chmod 600 "$tmp/replies.sqlite3"
  "$app" --render-replies "$tmp/replies.sqlite3" | tee "$tmp/replies.log"
  grep -qx 'PASS: 3 reply samples, 3 rounds' "$tmp/replies.log"
  exit 0
fi
failed=0
for style in classic simple; do
  echo "=== Myteam navigation ($style) ==="
  unset MYTEAM_SIMPLE
  if [[ $style == simple ]]; then export MYTEAM_SIMPLE=1; fi
  db="$tmp/$style.sqlite3"
  if [[ -n "$source_db" ]]; then cp "$tmp/snapshot.sqlite3" "$db"; fi
  if "$app" --render-pages "$db" | tee "$tmp/$style.log" &&
     grep -Eq '^scenarios=[1-9][0-9]* rounds=[1-9][0-9]* slow=0$' "$tmp/$style.log"; then
    echo "[x] $style 切换性能"
  else
    echo "[!] $style 未通过或缺少完整测试结果" >&2
    failed=1
  fi
done
if (( failed )); then exit 1; fi
# Remember which committed source tree passed, so a release build of the same code need not repeat it.
if [[ -z "$source_db" && -z "${MYTEAM_PERF_APP:-}" ]] && tree=$(bash "$root/scripts/perf-stamp.sh" tree); then
  echo "$tree" >"$(bash "$root/scripts/perf-stamp.sh" path)"
fi
if (( stress )); then
  echo '=== Myteam stress ==='
  # Stress writes to the draft. Reuse only a disposable fixture, never the source.
  if [[ -n "$source_db" ]]; then
    cp "$tmp/snapshot.sqlite3" "$tmp/stress.sqlite3"
  else
    (cd "$tmp" && sqlite3 classic.sqlite3 '.backup stress.sqlite3')
  fi
  unset MYTEAM_SIMPLE MYTEAM_PERF_SEED
  # Older builds print PASS even when slow steps were counted.
  if "$app" --render-stress "$tmp/stress.sqlite3" | tee "$tmp/stress.log" &&
     grep -Eq '^PASS: .* messages, slowest step .*, 0 over 250 ms$' "$tmp/stress.log"; then
    echo '[x] 输入、缩放和滚动压力测试'
  else
    echo '[!] 压测失败、出现超时步骤或缺少结果' >&2
    exit 1
  fi
fi
