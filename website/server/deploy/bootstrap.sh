#!/usr/bin/env bash
# Myteam 官网服务器一键初始化。用 root 在服务器上运行（例如腾讯云控制台「登录」打开的网页终端）：
#
#   curl -fsSL https://raw.githubusercontent.com/wdb-123/myteam-oss/main/website/server/deploy/bootstrap.sh -o bootstrap.sh
#   bash bootstrap.sh                 # 还没有域名：先用 http://服务器IP 访问
#   bash bootstrap.sh myteam.example.com   # 有域名后再跑一次，自动申请 HTTPS 证书
#
# 支持 Ubuntu / Debian / OpenCloudOS / TencentOS / CentOS / Rocky（x86_64 或 arm64，需要 systemd）。
# 可以重复运行：已有的密钥、数据库和备份不会被覆盖。开始前会显示主机名并要求输入 yes 确认。
#
# 做的事：
#   1. 安装 Node 22（官方二进制，校验 SHA-256）和 Caddy（官方二进制，校验 SHA-512）
#   2. 创建运行账号 myteam（只能写数据目录）和部署账号 deploy（只能重启官网服务）
#   3. 从开源仓库下载官网代码到 /srv/myteam-site
#   4. 生成 /etc/myteam-site.env（随机密钥和看板口令），安装 systemd 服务和每日备份
#   5. 配置 Caddy：没有域名时监听 80 端口，有域名时自动 HTTPS
#   6. 生成给 GitHub Actions 用的部署密钥，打印需要填到 GitHub 的内容
set -euo pipefail

DOMAIN=${1:-${MYTEAM_DOMAIN:-}}
REPO=${MYTEAM_REPO:-wdb-123/myteam-oss}
REF=${MYTEAM_REF:-main}
SITE=/srv/myteam-site
ENV_FILE=/etc/myteam-site.env
DEPLOY_USER=deploy
RUN_USER=myteam

say()  { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[注意] %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31m[失败] %s\033[0m\n' "$*" >&2; exit 1; }

[[ $(id -u) == 0 ]] || die '请用 root 运行：sudo bash bootstrap.sh'
command -v systemctl >/dev/null || die '需要 systemd'
if [[ -n "$DOMAIN" && ! "$DOMAIN" =~ ^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]; then die "域名格式不对：$DOMAIN"; fi
case $(uname -m) in
  x86_64|amd64) node_arch=x64; caddy_arch=amd64 ;;
  aarch64|arm64) node_arch=arm64; caddy_arch=arm64 ;;
  *) die "不支持的 CPU 架构：$(uname -m)" ;;
esac
# 已经装过官网的服务器只更新服务端，重装会用仓库里的首页覆盖线上首页
if [[ -f "$SITE/server/server.mjs" && "${MYTEAM_REINSTALL:-}" != 1 ]]; then
  die "这台服务器已经装过官网（$SITE）。只更新服务端和数据看板请用 update-server.sh；确定要整站重装请用 MYTEAM_REINSTALL=1 bash bootstrap.sh"
fi
# 80/443 已被 Caddy 以外的程序占用（例如 Nginx）时，Caddy 起不来，不要半途改动
if command -v ss >/dev/null; then
  busy=$(ss -ltnpH '( sport = :80 or sport = :443 )' 2>/dev/null | grep -v '"caddy"' | grep -o 'users:(("[^"]*"' | cut -d'"' -f2 | sort -u | tr '\n' ' ' || true)
  [[ -z "$busy" ]] || die "80/443 端口已被 ${busy}占用。这个脚本会装 Caddy 接管这两个端口；继续用现有的 Web 服务器请按 server/deploy/nginx.conf 配置反向代理"
fi
# 确认是在要做官网的那台服务器上（避免在自己电脑或别的机器上误装）
if [[ "${MYTEAM_YES:-}" != 1 ]]; then
  here_ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  printf '\n即将把这台机器配置成 Myteam 官网服务器：\n  主机名 %s\n  内网 IP %s\n会安装 Node、Caddy，创建 myteam / deploy 账号并占用 80、443 端口。\n' "$(hostname)" "${here_ip:-未知}"
  [[ -t 0 ]] || die '没有终端可以确认。确定要在这台机器上安装，请用 MYTEAM_YES=1 bash bootstrap.sh'
  read -r -p '确认在这台服务器上安装？输入 yes 继续：' answer
  [[ "$answer" == yes ]] || die '已取消，没有做任何改动'
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# ---------------------------------------------------------------- 基础工具
say '安装基础工具'
if command -v apt-get >/dev/null; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq curl ca-certificates tar xz-utils openssl rsync >/dev/null
elif command -v dnf >/dev/null; then
  dnf install -y -q curl ca-certificates tar xz openssl rsync >/dev/null
elif command -v yum >/dev/null; then
  yum install -y -q curl ca-certificates tar xz openssl rsync >/dev/null
else
  die '没找到 apt / dnf / yum'
fi

fetch() { curl -fsSL --retry 3 --connect-timeout 15 "$@"; }

# ---------------------------------------------------------------- Node 22
node_ok() {
  command -v node >/dev/null || return 1
  node -e 'const [a,b]=process.versions.node.split(".").map(Number);process.exit(a>22||(a===22&&b>=13)?0:1)' 2>/dev/null
}
if node_ok && [[ -x /usr/bin/node ]]; then
  say "Node 已安装：$(node -v)"
else
  say '安装 Node 22'
  node_dir=
  for base in https://nodejs.org/dist/latest-v22.x https://registry.npmmirror.com/-/binary/node/latest-v22.x; do
    if fetch "$base/SHASUMS256.txt" -o "$tmp/SHASUMS256.txt" 2>/dev/null; then
      name=$(awk -v a="linux-$node_arch.tar.xz" '$2 ~ a"$" {print $2; exit}' "$tmp/SHASUMS256.txt")
      [[ -n "$name" ]] || continue
      fetch "$base/$name" -o "$tmp/$name" || continue
      (cd "$tmp" && grep " $name\$" SHASUMS256.txt | sha256sum -c --quiet) || die "Node 安装包校验失败：$name"
      node_dir=/opt/${name%.tar.xz}
      rm -rf "$node_dir" && mkdir -p "$node_dir"
      tar -xJf "$tmp/$name" -C "$node_dir" --strip-components=1
      break
    fi
  done
  [[ -n "$node_dir" ]] || die '下载 Node 失败（nodejs.org 和 npmmirror 都连不上）'
  ln -sfn "$node_dir" /opt/node
  ln -sf /opt/node/bin/node /usr/bin/node
  node_ok || die 'Node 安装后版本仍不满足 22.13+'
  echo "Node $(node -v)"
fi

# ---------------------------------------------------------------- Caddy
if command -v caddy >/dev/null; then
  say "Caddy 已安装：$(caddy version | awk '{print $1}')"
else
  say '安装 Caddy'
  tag=$(curl -fsSI --retry 3 https://github.com/caddyserver/caddy/releases/latest | tr -d '\r' | awk -F/ 'tolower($1) ~ /^location:/ {print $NF}')
  [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die '读不到 Caddy 最新版本（GitHub 连不上）'
  v=${tag#v}
  name="caddy_${v}_linux_${caddy_arch}.tar.gz"
  url="https://github.com/caddyserver/caddy/releases/download/$tag"
  fetch "$url/$name" -o "$tmp/$name"
  fetch "$url/caddy_${v}_checksums.txt" -o "$tmp/caddy_checksums.txt"
  (cd "$tmp" && grep " $name\$" caddy_checksums.txt | sha512sum -c --quiet) || die 'Caddy 安装包校验失败'
  tar -xzf "$tmp/$name" -C "$tmp" caddy
  install -m 755 "$tmp/caddy" /usr/bin/caddy
  echo "Caddy $(caddy version | awk '{print $1}')"
fi
getent group caddy >/dev/null || groupadd --system caddy
id caddy >/dev/null 2>&1 || useradd --system --gid caddy --home-dir /var/lib/caddy --create-home --shell /usr/sbin/nologin caddy
mkdir -p /etc/caddy
if [[ ! -f /etc/systemd/system/caddy.service && ! -f /lib/systemd/system/caddy.service && ! -f /usr/lib/systemd/system/caddy.service ]]; then
  cat > /etc/systemd/system/caddy.service <<'UNIT'
[Unit]
Description=Caddy
Documentation=https://caddyserver.com/docs/
After=network-online.target
Wants=network-online.target

[Service]
Type=notify
User=caddy
Group=caddy
ExecStart=/usr/bin/caddy run --environ --config /etc/caddy/Caddyfile
ExecReload=/usr/bin/caddy reload --config /etc/caddy/Caddyfile --force
TimeoutStopSec=5s
LimitNOFILE=1048576
PrivateTmp=true
ProtectSystem=full
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE

[Install]
WantedBy=multi-user.target
UNIT
fi

# ---------------------------------------------------------------- 账号
say '创建账号'
id "$RUN_USER" >/dev/null 2>&1 || useradd --system --home-dir "$SITE" --no-create-home --shell /usr/sbin/nologin "$RUN_USER"
id "$DEPLOY_USER" >/dev/null 2>&1 || useradd --create-home --shell /bin/bash "$DEPLOY_USER"
echo "运行账号 $RUN_USER、部署账号 $DEPLOY_USER"

# ---------------------------------------------------------------- 代码
say "下载官网代码（$REPO@$REF）"
fetch "https://codeload.github.com/$REPO/tar.gz/$REF" -o "$tmp/src.tar.gz" || die '下载代码失败（GitHub 连不上）'
mkdir -p "$tmp/src"
tar -xzf "$tmp/src.tar.gz" -C "$tmp/src" --strip-components=1
[[ -f "$tmp/src/website/server/server.mjs" ]] || die '代码包里没有 website/server/server.mjs'
mkdir -p "$SITE/server/data"
rsync -a --delete \
  --exclude '/server/data/' --exclude '/downloads/' --exclude '/assets/*.mp4' --exclude '*.test.mjs' \
  "$tmp/src/website/" "$SITE/"
chown -R "$DEPLOY_USER:$RUN_USER" "$SITE"
find "$SITE" -path "$SITE/server/data" -prune -o -type d -exec chmod 755 {} + -o -type f -exec chmod 644 {} +
chown -R "$RUN_USER:$RUN_USER" "$SITE/server/data"
chmod 700 "$SITE/server/data"
echo "代码在 $SITE"

# ---------------------------------------------------------------- 配置
say '生成配置'
set_env() {  # set_env KEY VALUE：有就改，没有就加
  if grep -q "^$1=" "$ENV_FILE"; then sed -i "s|^$1=.*|$1=$2|" "$ENV_FILE"; else printf '%s=%s\n' "$1" "$2" >> "$ENV_FILE"; fi
}
if [[ ! -f "$ENV_FILE" ]]; then
  install -m 600 -o root -g root "$SITE/server/deploy/myteam-site.env.example" "$ENV_FILE"
  set_env APP_SECRET "$(openssl rand -hex 32)"
  set_env ADMIN_TOKEN "$(openssl rand -hex 16)"
  echo "已生成 $ENV_FILE"
else
  echo "保留已有的 $ENV_FILE"
fi
# 没有 HTTPS 时浏览器不会保存 Secure Cookie，登录会失败
if [[ -n "$DOMAIN" ]]; then set_env COOKIE_SECURE 1; else set_env COOKIE_SECURE 0; fi
chmod 600 "$ENV_FILE"

# ---------------------------------------------------------------- 服务
say '安装并启动官网服务'
install -m 644 "$SITE/server/deploy/myteam-site.service" \
  "$SITE/server/deploy/myteam-site-backup.service" \
  "$SITE/server/deploy/myteam-site-backup.timer" /etc/systemd/system/
systemctl daemon-reload
systemctl enable -q myteam-site myteam-site-backup.timer
systemctl restart myteam-site
systemctl start myteam-site-backup.timer
for _ in $(seq 1 20); do
  curl -fsS http://127.0.0.1:8765/api/health >/dev/null 2>&1 && break
  sleep 0.5
done
curl -fsS http://127.0.0.1:8765/api/health >/dev/null || { journalctl -u myteam-site -n 30 --no-pager >&2; die '官网服务没有启动'; }
echo '官网服务已运行'

# ---------------------------------------------------------------- Caddy 配置
say '配置 Caddy'
site_block() {
  cat <<'BLOCK'
	encode zstd gzip

	header {
		X-Content-Type-Options nosniff
		Referrer-Policy strict-origin-when-cross-origin
		-Server
	}

	@static path /assets/*
	handle @static {
		root * /srv/myteam-site
		header Cache-Control "public, max-age=86400"
		file_server
	}

	handle {
		reverse_proxy 127.0.0.1:8765 {
			header_up X-Forwarded-For {remote_host}
		}
	}
BLOCK
}
{
  echo '# 由 bootstrap.sh 生成。换域名请重新运行：bash bootstrap.sh 新域名'
  if [[ -n "$DOMAIN" ]]; then
    echo "$DOMAIN {"
    site_block | sed 's|^\t\tX-Content-Type-Options nosniff|\t\tStrict-Transport-Security "max-age=31536000"\n\t\tX-Content-Type-Options nosniff|'
    echo '}'
  else
    echo ':80 {'
    site_block
    echo '}'
  fi
} > /etc/caddy/Caddyfile
caddy fmt --overwrite /etc/caddy/Caddyfile >/dev/null 2>&1 || true
caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1 || { caddy validate --config /etc/caddy/Caddyfile; die 'Caddyfile 校验失败'; }
systemctl daemon-reload
systemctl enable -q caddy
systemctl restart caddy
sleep 2
systemctl is-active -q caddy || { journalctl -u caddy -n 30 --no-pager >&2; die 'Caddy 没有启动（80/443 端口可能被 nginx、apache 占用）'; }

# 系统防火墙（腾讯云的安全组/防火墙另需在控制台放行 80、443）
if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q 'Status: active'; then
  ufw allow 80/tcp >/dev/null; ufw allow 443/tcp >/dev/null
elif systemctl is-active -q firewalld 2>/dev/null; then
  firewall-cmd -q --permanent --add-service=http --add-service=https && firewall-cmd -q --reload
fi

# ---------------------------------------------------------------- 部署权限
say '配置 GitHub Actions 部署权限'
key=/root/myteam-deploy-key
[[ -f $key ]] || ssh-keygen -q -t ed25519 -N '' -C 'myteam-oss GitHub Actions' -f "$key"
home=$(getent passwd "$DEPLOY_USER" | cut -d: -f6)
install -d -m 700 -o "$DEPLOY_USER" -g "$DEPLOY_USER" "$home/.ssh"
touch "$home/.ssh/authorized_keys"
grep -qF "$(cut -d' ' -f2 "$key.pub")" "$home/.ssh/authorized_keys" || cat "$key.pub" >> "$home/.ssh/authorized_keys"
chown "$DEPLOY_USER:$DEPLOY_USER" "$home/.ssh/authorized_keys"; chmod 600 "$home/.ssh/authorized_keys"
systemctl_bin=$(command -v systemctl)
printf '%s ALL=(root) NOPASSWD: %s restart myteam-site\n' "$DEPLOY_USER" "$systemctl_bin" > /etc/sudoers.d/myteam-deploy
chmod 440 /etc/sudoers.d/myteam-deploy
visudo -cf /etc/sudoers.d/myteam-deploy >/dev/null || { rm -f /etc/sudoers.d/myteam-deploy; die 'sudoers 校验失败'; }

ssh_ok=0
for unit in ssh sshd; do systemctl is-active -q "$unit" 2>/dev/null && ssh_ok=1; done
ip=$(curl -fsS --max-time 3 http://metadata.tencentyun.com/latest/meta-data/public-ipv4 2>/dev/null || true)
[[ "$ip" =~ ^[0-9.]+$ ]] || ip=$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true)
[[ "$ip" =~ ^[0-9.]+$ ]] || ip=$(hostname -I | awk '{print $1}')
ssh_port=$( (sshd -T 2>/dev/null || true) | awk '$1=="port"{print $2; exit}')
ssh_port=${ssh_port:-22}
host_entry=$ip; [[ $ssh_port == 22 ]] || host_entry="[$ip]:$ssh_port"
known_hosts=$(for f in /etc/ssh/ssh_host_ed25519_key.pub /etc/ssh/ssh_host_ecdsa_key.pub /etc/ssh/ssh_host_rsa_key.pub; do
  [[ -f $f ]] && printf '%s %s\n' "$host_entry" "$(cut -d' ' -f1,2 "$f")"; done)

# ---------------------------------------------------------------- 结果
admin_token=$(grep '^ADMIN_TOKEN=' "$ENV_FILE" | cut -d= -f2-)
if [[ -n "$DOMAIN" ]]; then url="https://$DOMAIN"; else url="http://$ip"; fi
local_check=$(curl -fsS -o /dev/null -w '%{http_code}' -H "Host: ${DOMAIN:-localhost}" http://127.0.0.1/ 2>/dev/null || true)

cat <<DONE

============================================================
 Myteam 官网已就绪
============================================================
 网站        $url
 数据看板    $url/admin
 看板口令    $admin_token
             （保存在 $ENV_FILE，别发给别人）
 本机自检    Caddy → 官网 HTTP $local_check

 登录验证码  还没接邮件服务，验证码写在服务日志里：
             journalctl -u myteam-site -f
 宣传片      不在 Git 里，需要从 Mac 上传一次：
             scp website/assets/myteam-mac.mp4 $DEPLOY_USER@$ip:$SITE/assets/myteam-mac.mp4

 ---- GitHub Actions 自动部署 ----
 打开 https://github.com/$REPO/settings/secrets/actions ，新建 3 个 Secret：

 DEPLOY_TARGET
$DEPLOY_USER@$ip

 DEPLOY_KNOWN_HOSTS（下面几行整段复制）
$known_hosts

 DEPLOY_SSH_KEY：运行下面这条命令，把输出整段复制（含 BEGIN / END 两行）
   cat $key
 复制后可以删掉服务器上的私钥：rm $key
DONE
if [[ $ssh_port != 22 ]]; then
  echo
  echo " SSH 端口不是 22，再加一个 Secret："
  echo " DEPLOY_PORT"
  echo "$ssh_port"
fi
(( ssh_ok )) || warn 'SSH 服务没有运行，GitHub Actions 无法部署。请启动 sshd，并在腾讯云防火墙放行 SSH 端口。'
[[ "$local_check" =~ ^(200|308)$ ]] || warn "本机访问 Caddy 返回 $local_check，请看 journalctl -u caddy"
if [[ -n "$DOMAIN" ]]; then
  echo
  echo " 证书：域名 DNS 的 A 记录要指向 $ip，Caddy 会自动申请。查看进度：journalctl -u caddy -f"
fi
echo
echo ' 腾讯云控制台的防火墙 / 安全组需要放行 TCP 80 和 443。'
