# Myteam 开发交付

开发 Myteam 应用时，研发负责人和实现成员使用 [myteam-self-test](.agents/skills/myteam-self-test/SKILL.md)。从仓库根目录执行 `bash scripts/check.sh --list` 查看自测清单。

- 一般代码改动跑 `bash scripts/check.sh --quick`。
- 只交付一个 Myteam。合并当前功能并核对并行改动后，用 `bash scripts/build-app.sh release` 更新 `dist/Myteam.app`。版本号写在 Info.plist，不按版本或功能另存应用包。调试包留在 .build，旧进程有任务时不要强退。
- 版本说明写在 `CHANGELOG.md` 顶部（`## Myteam 版本号 · 小标题`），不再写进 README。对外发版按 [docs/RELEASING.md](docs/RELEASING.md)：提交后 `bash scripts/sync-oss.sh --release` 打 tag，由开源仓库 CI 构建、发 Release 并更新官网。
- 改动界面、会话、输入、模块切换或准备发布时跑 `bash scripts/check.sh --all`。新增页面在 `Sources/MyteamApp/PageBenchmark.swift` 补切入和返回验证。
- 交付时说明实测结果、最慢项、失败和未测项。只读评审、没有命令权限或缺少图形桌面时，明确哪些检查未执行。不要用业务数据库直接做压力测试。
