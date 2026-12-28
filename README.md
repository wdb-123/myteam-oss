<p align="center">
  <img src="docs/assets/banner.png" alt="Myteam · Mac 上的 AI 团队工作台" width="100%">
</p>

<p align="center">
  给 Codex、Cursor、Claude Code 分好岗位，在一个群聊里提需求，<br>
  秘书把任务派给合适的成员，进度、结果、用量和每个人的贡献在同一屏看清。
</p>

<p align="center">
  <a href="https://github.com/wdb-123/myteam-oss/releases"><img src="https://img.shields.io/github/v/release/wdb-123/myteam-oss?include_prereleases&label=%E4%B8%8B%E8%BD%BD&color=4fe3b0&labelColor=0b1520" alt="下载"></a>
  <a href="https://github.com/wdb-123/myteam-oss/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/wdb-123/myteam-oss/ci.yml?branch=main&label=CI&labelColor=0b1520" alt="CI"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20%C2%B7%20Apple%20%E8%8A%AF%E7%89%87-4fe3b0?logo=apple&labelColor=0b1520" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-6-4fe3b0?logo=swift&logoColor=white&labelColor=0b1520" alt="Swift 6">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0-4fe3b0?labelColor=0b1520" alt="AGPL-3.0"></a>
  <a href="https://github.com/wdb-123/myteam-oss/stargazers"><img src="https://img.shields.io/github/stars/wdb-123/myteam-oss?style=flat&color=4fe3b0&labelColor=0b1520" alt="Stars"></a>
</p>

<p align="center">
  <!-- SITE_LINK -->
  <a href="https://github.com/wdb-123/myteam-oss/releases"><b>下载公开测试版</b></a> ·
  <a href="https://myteam.sale/guide.html">使用说明</a> ·
  <a href="docs/guide.md"><b>使用文档</b></a> ·
  <a href="CHANGELOG.md"><b>更新记录</b></a> ·
  <a href="docs/ARCHITECTURE.md"><b>架构</b></a> ·
  <a href="CONTRIBUTING.md"><b>参与贡献</b></a>
</p>

## 能做什么

- **多工具统一调度**：Codex、Cursor、Claude Code（经 Cage）按岗位分配。额度和登录状态集中查看，不自动切换账号或开启付费。
- **群聊分工**：一句话交给秘书拆分，或 @ 多位成员分别派发、共同评审。执行过程和回复都留在群聊。
- **跨工具接着聊**：用 `/branch` 选中任一已收录对话，换员工、换工具继续，带入的文字发送前可预览。
- **团队记忆与权限**：公共知识、岗位记忆、共享资料分层授权。员工按需查证并注明来源。
- **本机优先**：团队数据、索引和关键词匹配都在你的 Mac 上完成，只有任务需要的内容会交给你选的模型。
- **用量与收益**：按员工查看任务、记忆命中和 Token 用量，团队经营结余和每个人的贡献一屏呈现。

## 文档

| 文档 | 内容 |
|---|---|
| [图解接入](https://myteam.sale/guide.html#downloads) | [下载清单](https://myteam.sale/agent.txt) · [Cage](https://myteam.sale/guide.html#cage) · [共享记忆](https://myteam.sale/guide.html#memory) · [SSH](https://myteam.sale/guide.html#remote) · [iPhone](https://myteam.sale/guide.html#phone) |
| [使用说明](docs/guide.md) | 群聊、员工、记忆、经营看板、数据与备份等日常操作 |
| [更新记录](CHANGELOG.md) | 每个版本的变化 |
| [架构](docs/ARCHITECTURE.md) | 模块划分和依赖规则 |
| [官网源码](website/README.md) / [服务端](website/server/README.md) | 产品官网、账号与统计服务、部署 |
| [发布流程](docs/RELEASING.md) | 版本号、tag、CI 和官网下载如何联动 |

## 安装

**公开测试版未经 Apple 公证。** 升级前先在「设置 → 历史与备份」备份团队数据。安装、派单、文献、iPhone 配对和故障排查见[使用说明](https://myteam.sale/guide.html)，安装后也可以从「设置 → 使用说明」离线查看。

从 [Releases](https://github.com/wdb-123/myteam-oss/releases) 下载最新的 `Myteam-<版本>-<构建号>.dmg`，把 Myteam 拖进「应用程序」。

- 需要 Apple 芯片（M 系列）Mac，macOS 14 或更高版本。
- 使用前在本机安装并登录要用的 AI 工具（Codex CLI、Cursor、Cage 等）。
- 当前版本未经 Apple 公证：首次打开如提示无法验证开发者，在「系统设置 → 隐私与安全性」点「仍要打开」。每个 Release 附有 SHA-256，可用 `shasum -a 256 文件名` 核对。

## 从源码构建

| 目标 | 下载和准备 |
| --- | --- |
| 直接使用 Mac 版 | [下载 DMG](https://github.com/wdb-123/myteam-oss/releases)，Apple 芯片、macOS 14 起，无需 Xcode |
| 在 Mac 上编译 | [下载完整源码 ZIP](https://github.com/wdb-123/myteam-oss/archive/refs/heads/main.zip)，或用 Git 克隆仓库。使用 Apple 芯片 Mac 和完整版 Xcode |
| 安装到 iPhone | 下载同一份完整源码，打开 `iPhone/MyteamPhone.xcodeproj`，按[真机签名和配对步骤](https://myteam.sale/guide.html#phone)操作。可以跳过 Mac 编译 |

### 1. 确认开发环境

本版通过验证的组合为 **Xcode 26.6、Swift 6.3.3**。这版 Xcode 需要 macOS Tahoe 26.2 至 26.x，详见 [Apple 系统要求](https://developer.apple.com/xcode/system-requirements)。先从 [Apple 开发者下载](https://developer.apple.com/download/all/?q=Xcode%2026.6) 登录 Apple 账号获取对应版本，启动一次，完成必需组件安装。

在终端运行 `xcodebuild -version` 和 `swift --version`。如果只找到 Command Line Tools，或者仍指向 Xcode 16.4，可在当前终端执行下面的命令，再核对版本。将路径改为你的 Xcode 实际安装位置。旧 SDK 可能在编译桌面共享时报告 `CIContext` 或 `SCShareableContent` 的并发错误。

```bash
export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
```

### 2. 解压并打包

完整解压 ZIP。打开终端，输入 `cd` 和一个空格，将解压出来的项目文件夹拖进终端，按回车。确认该目录里有 `Package.swift`、`Sources` 和 `scripts`。Git 克隆用户直接进入仓库根目录即可。

在已登录的 Mac 图形桌面上运行以下命令。首次编译和页面性能检查需要几分钟。单独运行 `swift build` 只生成调试程序。

```bash
bash scripts/build-app.sh release
```

### 3. 打开应用

成功后运行 `open dist/Myteam.app`，或用 Finder 打开项目里的 `dist` 文件夹，将 Myteam 拖进「应用程序」。本地生成的安装包在 `website/downloads/`，不会自动上传。只想生成 App 时可改用 `MYTEAM_LOCAL_ONLY=1 bash scripts/build-app.sh release`。

重新打包前，先等正在运行的任务结束并正常退出该目录中的 Myteam。需要验证功能时运行 `bash scripts/check.sh --quick`。[参与贡献](CONTRIBUTING.md)中有完整测试说明。

官网和账号、统计服务在 `website/`，说明见 [website/README.md](website/README.md) 和 [website/server/README.md](website/server/README.md)。

## 参与贡献

欢迎提 [Issue](https://github.com/wdb-123/myteam-oss/issues) 和 Pull Request。开发环境、自测要求和提交约定见 [CONTRIBUTING.md](CONTRIBUTING.md)。每个 PR 会由 GitHub Actions 自动构建并自测。

## 隐私

团队数据库和对话索引保存在本机。员工执行任务时，任务说明和它调取的内容会发给你为该员工选的模型。登录 Myteam 账号后，应用每次启动只发送版本号、系统版本这类使用统计，可在「设置 → 账号」关闭。详见 [隐私说明](website/privacy.html)。

## 许可证

[AGPL-3.0](LICENSE)：可以自由使用、修改和分发；修改后再分发，或作为网络服务提供给他人使用时，需要以同样的许可公开源代码。
