# 参与贡献

感谢你愿意改进 Myteam。

## 开发环境

- Apple 芯片 Mac，完整 Xcode 26.6（Swift 6.3.3）及兼容的 macOS。详见[源码构建与工具链检查](README.md#从源码构建)。
- 官网和服务端需要 Node 22.13+

```bash
swift build                     # 调试构建
bash scripts/check.sh --list    # 查看自测清单
```

## 提交前

- 一般改动：`bash scripts/check.sh --quick`
- 改界面、会话、输入或模块切换：`bash scripts/check.sh --all`（需要图形桌面）。新增页面在 `Sources/MyteamApp/Diagnostics/PageBenchmark.swift` 补切入和返回验证。
- 改官网服务端：`node --test website/server/server.test.mjs`
- 模块依赖规则见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)，`Tests/Scripts/CheckArchitecture.sh` 会检查。
- 不要用自己的业务数据库做压力测试，也不要提交数据库、日志、密钥或本机路径。

## Pull Request

- 一个 PR 只做一件事，说明改了什么、怎么验证的、哪些没测。
- 面向用户的变化，在 `CHANGELOG.md` 顶部的未发布版本段落里补一两句。
- 版本号和发布由维护者处理，流程见 [docs/RELEASING.md](docs/RELEASING.md)。

## 许可

提交的代码按 [AGPL-3.0](LICENSE) 授权。
