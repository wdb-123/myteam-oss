#!/usr/bin/env bash
# 把官网同步到服务器并重启服务。服务器第一次部署请先按 website/server/README.md 的「首次部署」做完。
# 用法：bash scripts/deploy-site.sh 用户@服务器 [远端目录，默认 /srv/myteam-site]
# 不会覆盖或删除服务器上的数据库和备份（server/data/）。
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
host=${1:-}
dest=${2:-/srv/myteam-site}
[[ -n "$host" ]] || { echo '用法：bash scripts/deploy-site.sh 用户@服务器 [远端目录]' >&2; exit 2; }

site="$root/website"
[[ -f "$site/release.js" ]] || { echo '还没有 release.js，先跑 bash scripts/publish-site.sh' >&2; exit 1; }
node --test "$site/server/server.test.mjs" >/dev/null || { echo '服务端测试没通过，停止部署。' >&2; exit 1; }

# 宣传片不在 Git 里（CI 也没有）。本地没有这个文件时保留服务器上的那份，不让 --delete 删掉。
keep_video=()
[[ -f "$site/assets/myteam-demo.mp4" ]] || keep_video=(--filter 'P /assets/myteam-demo.mp4')

echo "同步 $site/ → $host:$dest/"
rsync -az --delete --human-readable ${keep_video[@]+"${keep_video[@]}"} \
  --exclude '/server/data/' \
  --exclude '.DS_Store' \
  --exclude '*.test.mjs' \
  "$site/" "$host:$dest/"

echo '重启服务…'
# CI 里没有终端：MYTEAM_DEPLOY_BATCH=1 时不分配终端、sudo 不提示密码，服务器需允许部署账号免密码重启服务（见 website/server/README.md）
tty=-t sudo=sudo
[[ "${MYTEAM_DEPLOY_BATCH:-}" == 1 ]] && tty=-T sudo='sudo -n'
ssh "$tty" "$host" "$sudo systemctl restart myteam-site && sleep 1 && systemctl is-active myteam-site && curl -fsS http://127.0.0.1:8765/api/health"
echo
echo '部署完成。'
