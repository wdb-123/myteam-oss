# 发布流程

日常开发在私有仓库，开源仓库 [wdb-123/myteam-oss](https://github.com/wdb-123/myteam-oss) 只接收已提交的代码，CI 和发布都在开源仓库的 GitHub Actions 里跑。

```
私有仓库提交 ──sync-oss.sh──▶ 开源仓库 main ──▶ CI：服务端测试 + macOS 构建自测
                 --release ──▶ 开源仓库 tag vX.Y.Z ──▶ Release：构建 DMG → GitHub Release → 部署官网
```

## 版本号和 tag

- 版本号只写在 `Support/Info.plist`：`CFBundleShortVersionString`（如 0.26.40）和 `CFBundleVersion`（构建号，只增不减）。
- 每个对外版本一个 tag，格式 `v<版本号>`，如 `v0.26.40`。私有仓库和开源仓库打在同一份代码上。
- tag 和 Info.plist 不一致时，发布流程直接失败。
- 未公证的公开测试版在 CHANGELOG 对应标题写「公开测试版」。工作流会将它标为 GitHub Pre-release，核对时请直接打开对应 tag，不依赖 latest。
- 同步检查 website/guide.html 和安装入口。运行 `python3 Tests/Scripts/CheckGuide.py`，确认离线说明与当前功能一致。
- 已发布的 tag 不改、不删。发错了就升一个版本号重新发。
- 2026-12 之前的版本只有 `v0.25.11`、`v0.26.29` 两个 tag，之前的不补。

## 发一个新版本

1. 改 `Support/Info.plist` 的版本号和构建号。
2. 在 `CHANGELOG.md` 顶部加一段 `## Myteam 0.26.40 · 小标题`，写给用户看的变化。它会成为 GitHub Release 说明和官网「本次更新」。
   想让官网用更口语的说法，另写 `website/notes/0.26.40.md`。
3. 本机验收：`bash scripts/check.sh --all`，然后 `bash scripts/build-app.sh release` 更新 `dist/Myteam.app`（同时更新本机官网下载包）。
4. 提交，然后：
   ```bash
   bash scripts/sync-oss.sh --dry-run   # 先看会发布哪些文件、扫描有没有问题
   bash scripts/sync-oss.sh --release   # 同步代码、两个仓库打 tag 并推送
   ```
5. 在 <https://github.com/wdb-123/myteam-oss/actions> 看「Release」进度。成功后：
   - Releases 页面出现 `Myteam-0.26.40-<构建号>.dmg` 和 `.sha256`；
   - 配好部署密钥时，官网下载按钮自动换成新版本，「备用下载」指向 GitHub Release。

只同步代码不发版：`bash scripts/sync-oss.sh`。

## 不进开源仓库的内容

`scripts/oss-exclude.txt` 列出的目录（其他产品、调研和宣传资料、本机配置）不会同步，未提交的改动也不会。
同步前会扫描 API 密钥、私钥、本机路径、主机名和提交者的私人邮箱，命中就停止，不会推送。

## CI

| 工作流 | 触发 | 做什么 |
|---|---|---|
| `.github/workflows/ci.yml` | 推送到 main、每个 PR | Linux 上跑官网服务端测试和脚本语法检查；两个仓库使用 GitHub 标准 `macos-26-intel` 运行 `check.sh --quick`，并对 iPhone 工程做无签名构建。发布任务使用同类机器，通过 macOS SDK 交叉编译 Apple 芯片安装包，分别校验两个可执行文件的 arm64 架构。性能参考值来自运行器原生构建 |
| `.github/workflows/release.yml` | 推送 `v*` tag，或在 Actions 页面手动重跑 | 核对版本 → 自测 → 构建 → DMG → GitHub Release → 部署官网 |

CI 不跑 `check.sh --all` 的界面压力测试（需要已登录的图形桌面），只把页面切换性能作为参考项。发布前请在本机跑完 `--all`。

应用目前只做本机临时签名，没有 Apple 公证。以后有 Apple 开发者账号，可以在 Release 工作流里加签名和公证步骤。

## 官网自动部署

服务器第一次初始化用 `website/server/deploy/bootstrap.sh`：在服务器上以 root 运行，装好 Node、Caddy、服务、备份和部署账号，并打印下面这些 Secret 的值。

Release 工作流的最后一步把 `website/`（含新的 DMG 和下载信息）部署到你的服务器。在开源仓库
Settings → Secrets and variables → Actions 添加：

| Secret | 值 |
|---|---|
| `DEPLOY_TARGET` | `部署账号@服务器`，如 `deploy@1.2.3.4` |
| `DEPLOY_PATH` | 可选，默认 `/srv/myteam-site` |
| `DEPLOY_SSH_KEY` | 专门给 CI 用的 SSH 私钥（`ssh-keygen -t ed25519 -f myteam-deploy`，公钥加到服务器部署账号的 `authorized_keys`） |
| `DEPLOY_KNOWN_HOSTS` | 在自己电脑上运行 `ssh-keyscan 服务器地址` 的输出 |
| `DEPLOY_PORT` | 可选，SSH 端口不是 22 时填 |

服务器上允许部署账号免密码重启服务（只放行这一条命令）：

```bash
echo 'deploy ALL=(root) NOPASSWD: /usr/bin/systemctl restart myteam-site' | sudo tee /etc/sudoers.d/myteam-deploy
sudo chmod 440 /etc/sudoers.d/myteam-deploy
```

没配这些 Secret 时，部署步骤自动跳过并在摘要提示，GitHub Release 照常发布。下载该次运行的 website 制品，先比对 GitHub 的 DMG 与 SHA-256，再备份原站并先上传安装包、后替换静态页及 release.js 和 release.json。保留账号服务、数据和旧下载。上线后实测官网首页、使用说明及公开下载的校验值。宣传片不在 Git 里，部署时会保留服务器上已有的那份；宣传片更新后在本机跑一次 `bash scripts/deploy-site.sh` 上传。
