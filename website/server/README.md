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

## 手机遥控：配对与转发

Mac 与手机通过中继配对。原有邮箱账号会话和设备登记继续使用。

- **登记**：未登录的 Mac 点击配对时调用 `POST /api/remote/start` 获取随机设备身份。已登录的 Mac 沿用原令牌。
- **配对**：已登记的 Mac 调用 `POST /api/remote/invite` 获取单次 8 位码。刷新、取消、使用或 120 秒后失效。iPhone 扫码或手输，浏览器手输，调用 `POST /api/remote/claim` 提交配对码和手机公钥，仅得到限定到该 Mac 的设备会话。须在 Mac 核对六位数字并允许。申请超过 120 秒需重来。解除后会话失效。
- **邮箱**：`GET /api/auth/options` 公布可用性。生产环境的 console 模式关闭验证码发送、验证和回显，旧登录会话仍可用。
- **转发**：消息内容由两端用登记时交换的公钥加密，服务器不解读。对端确认收到后即删除，没取走的最多保留一天。
- **收消息用长轮询**，最多挂起 50 秒，要小于反向代理的读超时（`deploy/nginx.conf` 里是 60 秒）。设备 75 秒没来轮询算离线。

| 接口 | 谁调用 | 作用 |
|---|---|---|
| `POST /api/remote/devices` `{kind, name, publicKey}` | 两端 | 登记或更新本机。换公钥会作废原有配对 |
| `GET /api/remote/devices` | 两端 | 同账号下的设备、是否在线、和本机的配对状态 |
| `POST /api/remote/devices/remove` `{id?}` | 两端 | 移除本机，或同账号下的另一台 |
| `POST /api/remote/links` `{id}` | 手机 | 申请连接一台 Mac |
| `POST /api/remote/links/approve` `{id}` | Mac | 同意一台手机 |
| `POST /api/remote/links/remove` `{id}` | 两端 | 解除配对或拒绝申请 |
| `POST /api/remote/messages` `{to, body}` | 两端 | 给已配对的对端发一条密文，最长 64K 字符 |
| `GET /api/remote/poll?after=&wait=` | 两端 | 取消息。`after` 是已收到的最后一条编号，服务器据此删除；有新消息或配对变化时立即返回 |

限制：每个账号最多 10 台设备，每台设备最多积压 200 条，每台每分钟最多发 240 条。

服务端事件：`remote_device_add`（登记新设备）、`remote_paired`（配对成功）。

明文包的类型（服务器看不到，只在两端解开）：`hello`、`roster`、`task`、`accepted`、`reply`、`error`，以及 `steps`（任务进行中的最近几步，只发给在线的手机）、`asks`（员工等用户决定的问题，每次是完整清单）、`answer`（手机回答一个问题）。字段定义在 `Sources/MyteamCore/RemoteRelay.swift` 的 `RemotePacket`。

手机页面是 `website/remote.html` 和 `website/remote.js`，地址 `/remote`。本地调试不用启动 Myteam：`node scripts/remote-mock-mac.mjs` 会起一个临时服务器并扮演一台 Mac，按提示在浏览器打开页面登录即可。页面同一时间只保留一个轮询请求（浏览器会让相同地址的请求排队）。

## 开源仓库数据

看板最下面的「开源仓库」读 GitHub：Star、Fork、关注、未关闭 Issue/PR、每个 Release 的下载量。配了 `GITHUB_TOKEN` 后还有近 14 天的访问人数、克隆人数、来源网站和热门页面。

GitHub 只保留 14 天的访问量。服务端启动 30 秒后和之后每 6 小时读一次，按天存进 `github_daily` 表，所以 Star 增长和访问趋势可以看得比 14 天更久。打开看板时 15 分钟内用缓存，点「从 GitHub 重新读取」会立即刷新。

## 更新已上线的服务端

服务器已经在跑时，只更新服务端和数据看板，不动首页、视频、安装包和 Nginx/Caddy 配置：

```bash
curl -fsSL https://raw.githubusercontent.com/wdb-123/myteam-oss/main/website/server/deploy/update-server.sh -o update-server.sh
sudo bash update-server.sh
```

脚本先备份数据库和旧代码，再替换 `server/` 和 `admin.html` 并重启；新版本起不来时自动换回旧代码和旧数据库。`bootstrap.sh` 只用于新服务器，在已装好的服务器或 80/443 已被 Nginx 占用时会直接停下，不做改动。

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
| `MAIL_PROVIDER` | `console`（默认，只打印）、`tencent`（腾讯云邮件推送）、`resend`，或 `webhook` |
| `TENCENT_SECRET_ID` / `TENCENT_SECRET_KEY` / `TENCENT_SES_TEMPLATE_ID` / `TENCENT_SES_REGION` | 腾讯云邮件推送，见下面「腾讯云邮件推送」 |
| `TRUST_PROXY=1` | 在反向代理后面时打开，按代理传来的真实访客 IP 限流 |
| `DB_PATH` / `BACKUP_DIR` / `BACKUP_KEEP` | 数据库、备份目录、保留份数 |
| `EVENT_RETENTION_DAYS` | 原始事件保留天数，默认 400，0 为永久 |
| `PORT` / `HOST` | 默认 8765 / 127.0.0.1 |
| `GITHUB_REPO` | 看板里展示的开源仓库，默认 `wdb-123/myteam-oss`，设为空关闭 |
| `GITHUB_TOKEN` | 可选。fine-grained token，只授权这个仓库、Administration 只读，用来读访问量、克隆量和来源 |

只想放纯静态托管也可以：登录入口会自动隐藏，埋点请求静默失败，下载照常可用。但**不要上传 `server/` 目录**。

### 发验证码邮件：腾讯云邮件推送

腾讯云默认只允许用审核过的模板发信，验证码作为模板变量 `{{code}}` 填进去。

1. **开通**：打开 [邮件推送控制台](https://console.cloud.tencent.com/ses)，左上角地域选「广州」（服务器在海外也可选「中国香港」，和下面的 `TENCENT_SES_REGION` 保持一致）。
2. **发信域名**：「发信域名」→ 新建，填一个专门发信的子域名，例如 `mail.myteam.sale`。把页面给出的 SPF、DKIM、DMARC（和 MX）记录加到 myteam.sale 的 DNS，回来点「验证」，全部通过后才能发信。
3. **发信地址**：「发信地址」→ 新建，例如 `noreply@mail.myteam.sale`，发件人别名填 `Myteam`。
4. **模板**：「邮件模板」→ 新建，模板内容粘贴 [deploy/tencent-ses-code.html](deploy/tencent-ses-code.html)。提交审核，通过后记下模板 ID（一串数字）。
5. **API 密钥**：在 [访问管理 CAM](https://console.cloud.tencent.com/cam) 新建子用户，访问方式只勾「编程访问」，权限在策略里搜索「SES」，只关联邮件推送的全读写策略（一般叫 `QcloudSESFullAccess`），得到 SecretId 和 SecretKey。不要用主账号密钥。
6. **服务器配置**：编辑 `/etc/myteam-site.env`：

   ```bash
   MAIL_PROVIDER=tencent
   TENCENT_SECRET_ID=AKID...
   TENCENT_SECRET_KEY=...
   TENCENT_SES_TEMPLATE_ID=模板ID
   TENCENT_SES_REGION=ap-guangzhou
   MAIL_FROM=Myteam <noreply@mail.myteam.sale>
   ```

   然后 `sudo systemctl restart myteam-site`，在官网用自己的邮箱试一次登录。发送失败时页面提示「验证码邮件发送失败」，原因在 `journalctl -u myteam-site -n 50` 里（例如 `FailedOperation.NotAuthenticatedSender` 表示发信地址还没验证通过）。

新账号有每日发信量上限，用量大了在控制台申请提额。验证码按「触发类」发送，走即时通道。

### 发验证码邮件：其他服务

`MAIL_PROVIDER=resend`（需要 `RESEND_API_KEY`、`MAIL_FROM`），或 `webhook`（POST `{to, subject, text, html}` 到 `MAIL_WEBHOOK_URL`）。无论用哪家，都要在 DNS 加上它要求的 SPF、DKIM 记录，再加一条 DMARC（例如 `v=DMARC1; p=none`），否则验证码容易进垃圾箱。

### Mac 应用连哪个服务器

应用默认连官网 `https://myteam.sale`（`Sources/MyteamCore/AccountService.swift` 的 `AccountAPI.defaultServer`）。本地开发时让应用连本机服务：

```bash
defaults write local.myteam.staff myteam.account.server http://127.0.0.1:8765
defaults delete local.myteam.staff myteam.account.server   # 改回官网
```

覆盖地址只接受 https，或本机（127.0.0.1 / localhost）的 http。

### 已知限制

- 限流记在进程内存里，只适合单实例。要多实例部署，需要换成 Redis 之类的共享存储，SQLite 也要换成独立数据库。
- 隐私说明 `website/privacy.html` 里的联系方式还没填，上线前补上。
