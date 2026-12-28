#!/usr/bin/env bash
# perf-stamp.sh tree: hash of the committed code the performance gate measures; fails if it has local edits.
# perf-stamp.sh path: where the last passing hash is kept (shared by all worktrees of this clone).
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
paths=(Sources Package.swift)
case "${1:-}" in
  tree)
    git diff --quiet HEAD -- "${paths[@]}" 2>/dev/null || exit 1
    [[ -z $(git ls-files --others --exclude-standard -- "${paths[@]}") ]] || exit 1
    git rev-parse HEAD:Sources HEAD:Package.swift | shasum | cut -c1-40 ;;
  path) echo "$(git rev-parse --path-format=absolute --git-common-dir)/myteam-perf-pass" ;;
  *) echo 'Usage: perf-stamp.sh tree|path' >&2; exit 2 ;;
esac
