# 官网服务：账号、埋点、数据看板

一个 Node 进程，同时负责静态页面、邮箱验证码账号、埋点收集和数据看板。只用 Node 自带模块（需要 **Node 22.13+**，内置 `node:sqlite`），不用 `npm install`。

## 本地运行

```bash
node website/server/server.mjs
```

- 官网：http://127.0.0.1:8765/
- 数据看板：http://127.0.0.1:8765/admin ，口令在启动日志里（没设置 ADMIN_TOKEN 时每次启动随机生成一个）
- 验证码不发真邮件：会打印在终端里，登录弹窗里也会直接显示（仅限本地开发）
- 数据库：`website/server/data/myteam-site.db`，已加入 .gitignore。这是官网自己的库，和 Myteam 团队数据库无关

测试：

```bash
node --test website/server/server.test.mjs
```

## 有哪些数据

| 来源 | 事件 | 说明 |
|---|---|---|
| 官网 | `page_view` | 带 utm 参数和外部来源域名 |
| 官网 | `section_view` | 进入 flow / features / download / faq 区块，每页一次 |
| 官网 | `story_step` | 滚到第几段演示，每段一次 |
| 官网 | `video_watch` / `video_watch_30s` | 演示片可见且累计播放 8 秒 / 30 秒 |
| 官网 | `video_unmute`、`chapter_click`、`cta_click`、`nav_click`、`faq_open`、`scroll_depth` | 互动 |
| 官网 | `download_click` | 点下载按钮（带位置和版本） |
| 服务端 | `download_file` | 安装包真正被下载（从文件开头开始的请求才算） |
| 官网 | `auth_open`、`auth_code_sent`、`auth_success`、`auth_error` | 登录流程各步 |
| 服务端 | `account_signup`、`account_login`、`account_logout` | 只由服务端记录，前端伪造会被丢弃 |
| 应用 | `app_launch` | 已登录且没关闭「发送使用统计」时，每次启动一条：版本、构建号、macOS 版本、芯片、随机安装编号 |

不存 IP 地址。浏览器开了「请勿追踪」或 GPC 时官网不发任何事件。

想加新事件：前端调用 `MT.track('事件名', { 参数 })`，事件名只能是小写字母、数字和下划线。看板的「事件总览」会自动出现；要放进漏斗或图表，改 `store.mjs` 的 `stats()`。

## 数据库维护

- **版本迁移**：表结构版本记在 SQLite 的 `user_version` 里，启动时自动升级到最新。改表结构时只能在 `store.mjs` 的 `MIGRATIONS` 末尾追加一条，已发布的不要改。数据库版本比程序新时拒绝启动，防止旧版程序写坏新库。
- **自动清理**：服务启动时和之后每 6 小时清理一次：一天前的验证码、过期或退出超过 30 天的会话、超过 `EVENT_RETENTION_DAYS`（默认 400 天）的原始事件。
- **备份**：`node website/server/backup.mjs` 生成一致性快照，校验完整性后保留最近 `BACKUP_KEEP`（默认 14）份。服务运行时也能直接备份。恢复时停掉服务，把备份文件复制回 `DB_PATH`，再启动。
- **注销账号**：`DELETE /api/me`，需要传当前邮箱确认。会删除账号、会话和验证码，历史事件保留但去掉账号关联。

## 部署

部署用到的配置都在 `website/server/deploy/`：

| 文件 | 放到哪里 | 作用 |
|---|---|---|
| `myteam-site.env.example` | `/etc/myteam-site.env`（权限 600） | 环境变量：密钥、口令、邮件、数据保留 |
| `myteam-site.service` | `/etc/systemd/system/` | 运行服务，崩溃和重启后自动拉起，只能写数据目录 |
| `myteam-site-backup.service` + `.timer` | `/etc/systemd/system/` | 每天 03:30 备份数据库 |
| `Caddyfile` | `/etc/caddy/Caddyfile` | 推荐：自动申请和续期 HTTPS 证书，静态资源直接由 Caddy 发 |
| `nginx.conf` | `/etc/nginx/conf.d/myteam-site.conf` | 用 Nginx 时的替代配置，证书用 certbot |

### 首次部署（Ubuntu / Debian 为例）

1. 安装 Node 22.13+（例如从 NodeSource 安装 Node 22 LTS 或 24）和 Caddy。
2. 创建运行账号和目录，让你登录服务器的账号能上传代码：
   ```bash
   sudo useradd --system --home /srv/myteam-site --shell /usr/sbin/nologin myteam
   sudo mkdir -p /srv/myteam-site/server/data
   sudo chown -R "$USER":myteam /srv/myteam-site
   sudo chown -R myteam:myteam /srv/myteam-site/server/data
   sudo chmod 700 /srv/myteam-site/server/data
   ```
3. 在 Mac 上先上传一次代码（这时服务还没装，最后的重启会报错，忽略即可）：`bash scripts/deploy-site.sh 你@服务器`
4. 在服务器上放好配置并启动：
   ```bash
   cd /srv/myteam-site/server/deploy
   sudo install -m 600 myteam-site.env.example /etc/myteam-site.env   # 然后编辑，填 APP_SECRET、ADMIN_TOKEN、邮件
   sudo cp myteam-site.service myteam-site-backup.service myteam-site-backup.timer /etc/systemd/system/
   sudo systemctl daemon-reload
   sudo systemctl enable --now myteam-site myteam-site-backup.timer
   sudo cp Caddyfile /etc/caddy/Caddyfile    # 先把域名改成你的
   sudo systemctl reload caddy
   ```
5. 域名 DNS 的 A 记录指向服务器，打开 `https://你的域名/` 和 `/admin` 检查。

### 以后每次更新

```bash
bash scripts/build-app.sh release   # 会自动更新官网下载包
bash scripts/deploy-site.sh 你@服务器
```

`deploy-site.sh` 先跑服务端测试，再用 rsync 同步 `website/`（不碰服务器上的 `server/data/`），然后重启服务并检查 `/api/health`。

也可以交给 CI：发版打 tag 后，开源仓库的 Release 工作流会构建安装包、发 GitHub Release 并自动部署官网。需要配置的部署密钥和服务器权限见 [docs/RELEASING.md](../../docs/RELEASING.md#官网自动部署)。

### 环境变量

| 变量 | 说明 |
|---|---|
| `NODE_ENV=production` | 生产模式：必须设置 APP_SECRET 和 ADMIN_TOKEN，Cookie 加 Secure，不回显验证码 |
| `APP_SECRET` | 验证码摘要用的密钥，生成一次后不要改 |
| `ADMIN_TOKEN` | 数据看板口令 |
| `MAIL_PROVIDER` | `console`（默认，只打印）、`resend`，或 `webhook`（POST `{to, subject, text, html}` 到 `MAIL_WEBHOOK_URL`，可接阿里云/腾讯云邮件推送的转发服务） |
| `TRUST_PROXY=1` | 在反向代理后面时打开，按代理传来的真实访客 IP 限流 |
| `DB_PATH` / `BACKUP_DIR` / `BACKUP_KEEP` | 数据库、备份目录、保留份数 |
| `EVENT_RETENTION_DAYS` | 原始事件保留天数，默认 400，0 为永久 |
| `PORT` / `HOST` | 默认 8765 / 127.0.0.1 |

只想放纯静态托管也可以：登录入口会自动隐藏，埋点请求静默失败，下载照常可用。但**不要上传 `server/` 目录**。

### 发验证码邮件

邮件服务选好后，在服务商后台给你的发信域名加上它要求的 SPF、DKIM 记录，再加一条 DMARC 记录（例如 `v=DMARC1; p=none`），否则验证码很容易进垃圾箱。

### Mac 应用连哪个服务器

应用默认连 `http://127.0.0.1:8765`（本地开发）。正式上线后二选一：

- 改 `Sources/MyteamCore/AccountService.swift` 里的 `AccountAPI.defaultServer` 为正式 https 地址，再发版；
- 或者单台机器上临时覆盖：`defaults write local.myteam.staff myteam.account.server https://你的域名`

### 已知限制

- 限流记在进程内存里，只适合单实例。要多实例部署，需要换成 Redis 之类的共享存储，SQLite 也要换成独立数据库。
- 隐私说明 `website/privacy.html` 里的联系方式还没填，上线前补上。
