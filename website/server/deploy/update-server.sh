#!/usr/bin/env bash
# 只更新官网服务端（server/）和数据看板（admin.html），不动首页、图片、视频、安装包和 Nginx/Caddy 配置。
# 已经在运行的服务器上用 root 执行：
#   curl -fsSL https://raw.githubusercontent.com/wdb-123/myteam-oss/main/website/server/deploy/update-server.sh -o update-server.sh
#   sudo bash update-server.sh
#
# 步骤：备份数据库和旧代码 → 下载 myteam-oss 的代码 → 替换 server/ 和 admin.html → 重启 → 自检。
# 新代码起不来时自动换回旧代码和旧数据库。可选环境变量：MYTEAM_REPO、MYTEAM_REF（默认 main）。
set -euo pipefail

REPO=${MYTEAM_REPO:-wdb-123/myteam-oss}
REF=${MYTEAM_REF:-main}
SITE=${MYTEAM_SITE:-/srv/myteam-site}
SERVICE=myteam-site
DATA="$SITE/server/data"

say()  { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[注意] %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31m[失败] %s\033[0m\n' "$*" >&2; exit 1; }

[[ $(id -u) == 0 ]] || die '请用 root 运行：sudo bash update-server.sh'
[[ -f "$SITE/server/server.mjs" ]] || die "$SITE 里没有官网服务。新服务器请用 bootstrap.sh"
systemctl cat "$SERVICE" >/dev/null 2>&1 || die "没有 $SERVICE 服务。新服务器请用 bootstrap.sh"

healthy() {
  for _ in $(seq 1 20); do
    curl -fsS http://127.0.0.1:8765/api/health >/dev/null 2>&1 && return 0
    sleep 0.5
  done
  return 1
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
stamp=$(date +%Y%m%d-%H%M%S)
owner=$(stat -c %U:%G "$SITE/server/server.mjs")
run_owner=$(stat -c %U:%G "$DATA" 2>/dev/null || echo "$owner")

say "下载 $REPO@$REF"
curl -fsSL --retry 3 --connect-timeout 15 "https://codeload.github.com/$REPO/tar.gz/$REF" -o "$tmp/src.tar.gz" || die '下载代码失败（GitHub 连不上）'
mkdir -p "$tmp/src"
tar -xzf "$tmp/src.tar.gz" -C "$tmp/src" --strip-components=1
new="$tmp/src/website"
[[ -f "$new/server/server.mjs" && -f "$new/admin.html" ]] || die '代码包里没有 website/server/server.mjs 或 website/admin.html'
node --check "$new/server/server.mjs" || die '新代码语法检查没通过，没有做任何改动'

say '备份'
code_backup="/var/backups/myteam-site-code-$stamp.tar.gz"
mkdir -p /var/backups
tar -czf "$code_backup" -C "$SITE" --exclude 'server/data' server admin.html 2>/dev/null \
  || tar -czf "$code_backup" -C "$SITE" --exclude 'server/data' server
echo "旧代码：$code_backup"
db_backup=''
if [[ -f "$DATA/myteam-site.db" ]]; then
  if systemctl cat myteam-site-backup.service >/dev/null 2>&1; then
    systemctl start myteam-site-backup.service || die '数据库备份失败，没有做任何改动'
  else
    (cd "$SITE" && runuser -u "${run_owner%%:*}" -- node server/backup.mjs) || die '数据库备份失败，没有做任何改动'
  fi
  db_backup=$(ls -t "$DATA"/backups/myteam-site-*.db 2>/dev/null | head -1)
  [[ -n "$db_backup" ]] || die '没找到刚生成的数据库备份，没有做任何改动'
  echo "数据库：$db_backup"
fi

rollback() {
  warn '新版本没有起来，换回旧代码和旧数据库'
  journalctl -u "$SERVICE" -n 30 --no-pager >&2 || true
  systemctl stop "$SERVICE" || true
  tar -xzf "$code_backup" -C "$SITE"
  if [[ -n "$db_backup" ]]; then
    install -m 600 -o "${run_owner%%:*}" -g "${run_owner##*:}" "$db_backup" "$DATA/myteam-site.db"
    rm -f "$DATA/myteam-site.db-wal" "$DATA/myteam-site.db-shm"
  fi
  systemctl start "$SERVICE"
  if healthy; then die '已换回旧版本，服务正常。上面是新版本的报错'; fi
  die '换回旧版本后服务仍没起来，请看 journalctl -u myteam-site'
}

say '替换 server/ 和 admin.html'
rsync -a --delete --exclude '/data/' --exclude '*.test.mjs' "$new/server/" "$SITE/server/"
install -m 644 "$new/admin.html" "$SITE/admin.html"
chown -R "$owner" "$SITE/server" "$SITE/admin.html"
chown -R "$run_owner" "$DATA"
find "$SITE/server" -path "$DATA" -prune -o -type d -exec chmod 755 {} + -o -type f -exec chmod 644 {} +
chmod 700 "$DATA"

say "重启 $SERVICE"
systemctl restart "$SERVICE"
healthy || rollback
sleep 1
systemctl is-active -q "$SERVICE" || rollback
echo "服务正常：$(curl -fsS http://127.0.0.1:8765/api/health)"

# 本机直接问 Node，确认看板和接口都在
admin_page=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8765/admin)
admin_api=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:8765/api/admin/github)
echo "Node 本机：/admin $admin_page，/api/admin/github $admin_api（401 表示需要口令，正常）"

env_has() { grep -Eq "^$1=.+" /etc/myteam-site.env 2>/dev/null; }
mail=$(grep -E '^MAIL_PROVIDER=' /etc/myteam-site.env 2>/dev/null | cut -d= -f2- || true)
echo
echo "验证码邮件：${mail:-console（只写日志，用户收不到）}"
env_has GITHUB_TOKEN && echo 'GitHub 访问量：已配置令牌' || echo 'GitHub 访问量：没配 GITHUB_TOKEN，看板只显示 Star、Fork、下载量'
echo "回滚用的旧代码 $code_backup${db_backup:+，数据库 $db_backup}"

if systemctl is-active -q nginx 2>/dev/null; then
  cat <<'NGINX'

外网要能打开看板，Nginx 的 myteam.sale server 块里需要有下面两段（已有就不用加）。
它们只开放看板，登录接口 /api/auth、/api/me 继续保持关闭，等验证码邮件接通再开：

    location = /admin {
        proxy_pass http://127.0.0.1:8765;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
    location ^~ /api/admin/ {
        proxy_pass http://127.0.0.1:8765;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
    }

改完执行：nginx -t && systemctl reload nginx
NGINX
fi
