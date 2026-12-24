# Myteam 官网

页面本身是纯静态的，不需要构建。要用账号注册登录和数据统计，就用 `server/` 里的 Node 服务运行整个目录。只放到静态托管（Nginx、Cloudflare Pages、OSS/COS 等）也能用：登录入口会自动隐藏，下载照常可用。

```
website/
├── index.html        页面
├── styles.css
├── site.js           滚动播放 + 读取下载信息
├── track.js          埋点
├── account.js        邮箱验证码登录 / 注册
├── admin.html        数据看板（/admin）
├── privacy.html      隐私说明
├── server/           Node 服务：账号、埋点、看板接口
├── release.js        下载信息（自动生成，页面用）
├── release.json      下载信息（自动生成，给其他程序用）
├── notes/            可选：面向用户的更新说明，<版本号>.md
├── assets/           图标、宣传片 myteam-mac.mp4
└── downloads/        安装包（自动生成，只保留最近 3 个）
```

## 发布新版本后，官网自动有下载链接

`bash scripts/build-app.sh release` 更新 `dist/Myteam.app` 之后，会自动调用 `scripts/publish-site.sh`：

1. 把 `dist/Myteam.app` 打成 `downloads/Myteam-<版本>-<构建号>.dmg`（拖到「应用程序」的安装盘）。
2. 算出大小和 SHA-256，从 `Support/Info.plist` 读版本号、构建号和最低系统版本。
3. 写入 `release.js` / `release.json`，页面上所有「下载」按钮、版本号和更新说明随之更新。
4. 官网使用 16:9 的 Mac 横版，9:16 竖版单独用于社交平台。将压缩后的横版放入 `assets/myteam-mac.mp4`，更新首页视频链接的版本参数。打包时默认保留轻量版，显式传入 `MYTEAM_SITE_VIDEO` 可替换。

这一步失败不会影响应用本身的发布，可以单独补跑：

```bash
bash scripts/publish-site.sh
```

更新说明默认取 CHANGELOG.md 中当前版本的段落。想写给用户看的版本，就新建 `website/notes/0.26.40.md`（版本号对应 Info.plist），存在时优先使用。

## 本地预览

带账号和埋点（推荐）：

```bash
node website/server/server.mjs
```

只看静态页面：`python3 scripts/serve-site.py`。两个都在 http://127.0.0.1:8765/ ，都支持 Range 请求。不要用 `python3 -m http.server`，它不支持 Range，视频没法按章节跳转。

账号、埋点、数据看板（`/admin`）和部署时要配的环境变量，见 [server/README.md](server/README.md)。

## 部署注意

- **只用静态托管时，不要上传 `server/` 目录**：里面有服务端代码和数据库（含注册邮箱），静态托管会把它们直接公开。用 Node 服务运行时，`server/`、`notes/` 和 README 不会被对外提供。
- 把 `website/` 上传即可。`downloads/` 和 `assets/*.mp4` 已加入 .gitignore，不会进 Git，部署时要一起传。
- 服务器需要支持 HTTP Range（主流托管都支持），视频才能按章节跳转播放。
- 安装包目前是本机签名、没有经过 Apple 公证，用户首次打开需要在「系统设置 → 隐私与安全性」点「仍要打开」。页面上已经写了这一步。之后加上 Developer ID 签名和公证，就可以把这段说明删掉。
- 正式上线确定域名后，可以在 `index.html` 补 `<link rel="canonical">` 和 og:url。
