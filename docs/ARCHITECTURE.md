# Myteam 技术框架

一句话：**群聊是唯一入口，岗位拥有能力，AI 工具只是可替换的引擎，记录属于团队。**

```
你（CEO）
  └ 群聊 ─ 秘书：分派 · 查找                       SecretaryRouter / TeamSearch
       └ 岗位成员（销售、采购、研发、财务……）       Role.duty
            ├ 能力模块：这个岗位会做什么、怎么做      Capability
            ├ 引擎：Codex / Cursor / Claude Code     AgentAdapter
            └ 共用记录
                 ├ 项目记忆、决定、执行记录           ProjectMemory / Decision / RunRecord
                 ├ 对话查找（读取本机三个工具的历史）   TeamSearch
                 └ 经营记录：客户、产品、采购、生产、问题 Customer / Business
```

## 模块与依赖

Myteam 是原生 macOS 应用。箭头从调用方指向依赖，模块由 [Package.swift](../Package.swift) 定义。

```text
MyteamApp ────┬──→ MyteamNavigation ────┐
              ├──→ MyteamChat ──────────┤
              ├──→ MyteamEmployees ─────┤
              ├──→ MyteamExecution ─────┤
              ├──→ MyteamProjects ──────┤
              ├──→ MyteamOperations ────┤
              ├──→ MyteamRoutines ──────┤
              ├──→ MyteamConversations ─┤
              ├──→ MyteamMigration ─────┤
              ├──→ MyteamSkills ────────┤
              ├──→ MyteamDevices ───────┤
              ├──→ MyteamSettings ──────┤
              ├──→ MyteamStudio ────────┤
              ├──→ MyteamRadar ─────────┤
              ├──→ MyteamDesktop ───────┤
              ├──→ MyteamResearch ──────┤
              ├──→ MyteamPlugins ───────┤
              ├──→ MyteamFixtures ──────┤  (Diagnostics)
              └─────────────────────────┤
MyteamMemory ───────────────────────────┴──→ MyteamCore ──┬──→ MyteamSQLite
                                                          └──→ MyteamUnzst
```

| 开发任务 | 主要入口 | 职责 |
| --- | --- | --- |
| 启动和退出 | [MyteamApp.swift](../Sources/MyteamApp/MyteamApp.swift) | 组装工作台、处理启动参数与应用生命周期。预览、压测和离线验收实现放在 `Diagnostics/`，随应用编译。 |
| 界面 | [Workbench.swift](../Sources/MyteamApp/Presentation/Shell/Workbench.swift)、[Presentation](../Sources/MyteamApp/Presentation) | 组合原生视图、绑定输入、显示确认单，决定哪些页面保留在内存中。视图按功能分在 Chat、Employees、Projects、Studio、Operations、Schedule、Shell 子目录。 |
| 页面导航 | [WorkspaceRouter](../Sources/MyteamNavigation/WorkspaceRouter.swift)、[WorkspaceActions](../Sources/MyteamApp/Navigation/WorkspaceActions.swift) | 路由器管理页面、看板与目标对象。应用层解析报告、检查模式、写入本机偏好。 |
| 工作台用例 | [Application](../Sources/MyteamApp/Application)、[AppStore](../Sources/MyteamApp/Application/AppStore.swift) | 组装工作台实例，协调跨模块操作、项目推进和存档。保留已有界面绑定。 |
| 聊天 | [MyteamChat](../Sources/MyteamChat)、[聊天操作](../Sources/MyteamApp/Application/Chat) | `ChatSession` 管理草稿、收件人和模型选择。`Plan` 复核确认单，`ChatSubmission` 提交日程和派单。应用层协调搜索、附件、秘书和跳转。 |
| 员工 | [MyteamEmployees](../Sources/MyteamEmployees)、[员工操作](../Sources/MyteamApp/Application/Employees) | `EmployeeDirectory` 处理员工编辑、招聘和改名。`EmployeeHistory` 负责历史分页、来源解析和上下文。目录选择器留在展示层。 |
| AI 执行 | [MyteamExecution](../Sources/MyteamExecution)、[执行操作](../Sources/MyteamApp/Application/Execution) | `RunCoordinator` 管理并发、取消、进度、额度和秘书队列。成员任务、团队委派、项目试做、秘书调用与结果处理分别实现。 |
| 项目 | [MyteamProjects](../Sources/MyteamProjects)、[项目操作](../Sources/MyteamApp/Application/Projects) | ProjectSession 保存预览来源、负责人和选择状态。ProjectProgress 推进审批与派单。ProjectCatalog 在后台扫描项目，页面只接收结果。 |
| 经营 | [MyteamOperations](../Sources/MyteamOperations)、[经营操作](../Sources/MyteamApp/Application/Operations) | OperatingRecords 处理月份、日报选择和过期时间。存档扩展统一校验月报、客户及经营记录。 |
| 定时任务 | [MyteamRoutines](../Sources/MyteamRoutines)、[定时任务操作](../Sources/MyteamApp/Application/Routines) | RoutineSession 维护表单、报告缓存和检查周期。RoutineSchedule 处理到期、重试、通知与执行状态。SkillWatch 处理岗位复核。 |
| 会话索引 | [MyteamConversations](../Sources/MyteamConversations)、[ConversationActions](../Sources/MyteamApp/Application/ConversationActions.swift) | ConversationCatalog 管理目录、增量扫描、搜索和归属编辑。员工历史分页仍归 MyteamEmployees。 |
| 数据迁移 | [MyteamMigration](../Sources/MyteamMigration)、[MigrationActions](../Sources/MyteamApp/Application/MigrationActions.swift) | TeamTransfer 负责旧存档导入、快照打包、恢复暂存和下次打开时切换。应用层检查任务状态并等待保存完成。 |
| 技能管理 | [MyteamSkills](../Sources/MyteamSkills)、[SkillActions](../Sources/MyteamApp/Application/SkillActions.swift) | SkillLibrary 合并内置和团队版本，校验导入预览与审批。SkillSources 管理来源密钥和每项审批的查询任务。 |
| 设备管理 | [MyteamDevices](../Sources/MyteamDevices)、[DeviceActions](../Sources/MyteamApp/Application/DeviceActions.swift)、[设备页面](../Sources/MyteamApp/Presentation/Devices) | DeviceStore 管理设备卡片和凭证操作。后台列表只读取元数据，复制操作留在展示层。 |
| 应用配置 | [MyteamSettings](../Sources/MyteamSettings)、[SettingsActions](../Sources/MyteamApp/Application/SettingsActions.swift) | AppSettings 处理本机偏好、启动会话、项目信任、工具准备和账号状态。临时工作台不注入本机偏好存储。 |
| 演示数据 | [MyteamFixtures](../Sources/MyteamFixtures)、[WorkbenchFixtures](../Sources/MyteamApp/Diagnostics/WorkbenchFixtures.swift) | 生成预览和压测所需的内存数据。应用中仅 Diagnostics 可导入此模块。设备预览另用测试数据库或副本。 |
| 视频创作 | [MyteamStudio/Video](../Sources/MyteamStudio/Video)、[StudioVideoActions](../Sources/MyteamApp/Application/Studio/StudioVideoActions.swift) | 视频时长、方向、脚本导入及本机和 AI 编排。StudioDirector 负责底层图像分析和导出，RoughCut 负责粗剪与字幕，StudioCue 和 Audible 处理字幕时间与有声片段。 |
| 素材管理 | [MyteamStudio/Assets](../Sources/MyteamStudio/Assets)、[StudioMediaActions](../Sources/MyteamApp/Application/Studio/StudioMediaActions.swift) | 管理素材引用、去重和筛选。参考片、原素材和成片单独选择，StudioLibrary 负责文件读写。 |
| 渠道运营 | [MyteamStudio/Channels](../Sources/MyteamStudio/Channels)、[StudioChannelActions](../Sources/MyteamApp/Application/Studio/StudioChannelActions.swift) | ChannelHandoff 校验计划、审核版本与成片，给出交接目标。渠道计划的暂存、公众号官方接口和 AiToEarn 查询也在这里。浏览器与剪贴板操作留在展示层。 |
| 分发与回执 | [MyteamStudio/Publishing](../Sources/MyteamStudio/Publishing)、[StudioPublishingActions](../Sources/MyteamApp/Application/Studio/StudioPublishingActions.swift) | PublicationBatch 组织账号复核、暂存和逐项提交。PublicationHost 提供实际账号、存档和平台调用，测试可以替换它。DistributionAPI 对接抖音、快手和 Upload-Post，CampaignFigures 汇总渠道数据。 |
| 平台账号 | [MyteamStudio/Accounts](../Sources/MyteamStudio/Accounts)、[StudioAccountActions](../Sources/MyteamApp/Application/Studio/StudioAccountActions.swift) | 会话在主线程维护可见状态。钥匙串按服务商使用独立后台串行队列，界面只读授权状态快照。恢复时先取凭证，在线核实后再次比对，丢弃失效请求和已被替换的授权。 |
| 客户雷达 | [MyteamRadar](../Sources/MyteamRadar)、[RadarActions](../Sources/MyteamApp/Application/Operations/RadarActions.swift) | 自动搜索的节奏（何时规划、何时搜、每天几轮）、搜索词拆分、新结果筛选和分批，以及交给销售的任务文字。线索登记仍在 Core，见下文。 |
| 文献库 | [MyteamResearch](../Sources/MyteamResearch)、[ResearchActions](../Sources/MyteamApp/Application/Research/ResearchActions.swift)、[文献页](../Sources/MyteamApp/Presentation/Research/ResearchPanel.swift) | 从成员回复和写入的文件里认出论文（arXiv、DOI、PDF、解读 Markdown），按 arXiv 号、DOI、标题去重合并，标签筛选和搜索，以及「问文献库」交给研究成员的任务文字。成员任务结束时由 `AppStore.complete` 收录，首次打开页面在后台读一遍已有聊天。条目类型 `Paper` 随存档留在 Core，存在 `papers` 表。 |
| 插件包 | [MyteamPlugins](../Sources/MyteamPlugins)、[Plugins](../Sources/MyteamApp/Plugins) | 按 Claude Code 和 Codex 的规则读取插件（清单、MCP 服务、技能），安装与卸载插件文件夹，在 macOS 沙盒里运行 MCP 进程；应用层负责市场、权限确认和沙盒网页。规则见 [PLUGINS.md](PLUGINS.md)。 |
| 远程桌面 | [MyteamDesktop](../Sources/MyteamDesktop)、[Desktop](../Sources/MyteamApp/Desktop) | `DesktopStream` 实现 VNC 握手、Tight 解码和 Windows GPU 视频流，`DesktopPairing` 生成配对命令并解析缩略图，`DesktopKeychain` 和 `DesktopVault` 保存连接密码。SSH 进程、Linux 高速组件（读取应用资源）、会话、Cage 虚拟环境面板与页面留在应用层。 |
| 业务规则 | [ProjectWorkflow](../Sources/MyteamCore/Projects/ProjectWorkflow.swift)、`Initiative/`、`Workspace/` | 校验项目和目录占用、生成待执行任务。业务规则可用内存数据测试。 |
| 数据持久化 | [Persistence](../Sources/MyteamCore/Persistence) | 建表、迁移、记录映射、并发版本检查、备份与恢复。会话、消息索引、凭证和路径重写按用途拆分。 |
| SQLite 连接 | [SQLiteConnection](../Sources/MyteamSQLite/SQLiteConnection.swift) | 打开团队库、设置文件权限、绑定参数、执行语句、加锁和回滚。模块只依赖 Foundation 和 SQLite3。 |

### 宣发中心的分层

[MarketingStudio](../Sources/MyteamApp/Presentation/Studio/MarketingStudio.swift) 组装导航、弹窗与预览播放器。[七个页面](../Sources/MyteamApp/Presentation/Studio) 按职责绑定同一份 [StudioSession](../Sources/MyteamApp/Application/Studio/StudioSession.swift)。切换页面或作品前先保存编辑内容，保存失败时保留原稿。工作台仍用 studioBusy 保护正在剪辑或分发的作品。

- **素材与成片**  添加素材时先在副本中检查 12 份原素材的上限。移出当前剪辑只更新引用。选用其他作品的素材时保留原文件所属作品。
- **平台分发**  用户确认后，依次核对视频、账号和项目审核。全部目标核对成功才暂存待核实记录。等待数据库写入后逐项提交，每次提交前复查审核，每份回执保存完成后再处理下一项。发生异常时保留待核实状态，避免自动重发。
- **渠道交接**  先保存待核实记录，再执行浏览器交接或创建平台草稿。公众号草稿保存和回读均不标记为已发布。日报和累计指标由 [StudioReportActions](../Sources/MyteamApp/Application/Studio/StudioReportActions.swift) 分别处理。

[模块测试](../Tests/MyteamCoreTests/StudioModuleChecks.swift) 使用模拟发布端验证失败顺序。[会话测试](../Sources/MyteamApp/Diagnostics/StudioSessionChecks.swift) 通过临时数据库验证切页和恢复。运行 .build/debug/MyteamSmokeTests --check-distribution 可额外验证本地视频编码、解码与模拟分发。

### 宣发中心和客户雷达留在 Core 的部分

宣发中心的逻辑都在 MyteamStudio，按视频、素材、渠道、分发、账号分子目录。这些部分共用平台接口和账号，所以放在同一个模块。客户雷达的搜索和任务文字在 MyteamRadar。以下内容仍在 MyteamCore：

- **存档类型**  `Business` 保存 `Campaign` 和 `Radar`，所以作品、回执、渠道计划、分镜、素材引用（`Marketing.swift`、`ChannelPlan.swift`、`StudioLibrary.swift`）和线索（`Radar.swift`）留在 Core。迁移包也要读写 StudioLibrary。
- **成员回复登记**  `Governance` 解析成员回复时，调用 `Radar` 的登记、调整搜索词和来源请求。这部分与联系方式隐去规则一起留在 `Radar.swift`。
- **公开资料采集**  `PublicSearch` 和 `CollectRequest` 由技能来源、聊天审批、执行上下文和雷达共用。
- **本机渠道会话**  `ChannelVault`、`ChannelSession`、`SocialUpload` 由应用启动参数 `--verify-channel-vault`、`--migrate-channel-vault` 直接调用，并由 `Tests/Scripts/CheckChannelSession.py` 读取源码。
- `ReportSeries`（聊天报告图表）和 `ChatMovie`（聊天附件）不属于宣发中心。

### 页面和任务的路由

界面通过 `navigate(to:)` 或 `openBoard`、`openDesktop`、`openStudio` 等带目标的方法发起跳转。`page` 是底层页面，文件看板打开时 `activePage` 为 nil。选择任意页面都会关闭看板，重新选择工作台会展开聊天。草稿、收件人和输入框生命周期由工作台保留。默认文件列表可以缓存，报告、带筛选的文件页和远程桌面离开后卸载。

秘书给成员分配任务走 `MyteamCore/Routing/`。项目立项时，`ProjectActions.swift` 里的 `AppStore.launch` 调用 `Business.addInitiative`，再由 `Workspace.beginReadyWork` 生成任务。应用负责安排保存、启动执行和展示结果。

### 功能之间如何协作

各功能模块和演示数据模块在项目内只依赖 MyteamCore。跨模块流程由 MyteamApp 组织。新增功能时，把需要独立测试的规则放在对应模块，把涉及跳转、保存、其他功能的调用放在 `Application/`。模块导入限制由 [CheckArchitecture.sh](../Tests/Scripts/CheckArchitecture.sh) 检查。

- **会话索引**  启动时从 SQLite 读取已存目录，后台扫描逐项写入。目录编辑后递增版本，忽略早于编辑启动的旧读取。临时工作台仅查询传入的数据库。
- **备份与恢复**  [FilePanels](../Sources/MyteamApp/Presentation/Shell/FilePanels.swift) 获取路径，应用层向迁移模块传入会话读取函数。恢复到独立暂存文件，成功后再替换待启用的数据库。StorePersistence 下次打开前调用 TeamTransfer.open，保留原库。
- **技能审批**  导入预览只做大小、格式和岗位校验。用户确认后通过 AppStore.commit 写入版本和启用状态。公开资料查询完成时，应用层再次确认对应问题仍待处理。
- **改名**  `AppStore.commit` 先把当前输入合并到候选存档。员工模块按稳定 ID 更新档案，只改写开头匹配的提及。校验成功后一起提交。更换引擎时，应用层通知聊天模块清理该员工的模型选择。
- **发送**  聊天层检查草稿、附件和引用，应用层复核目录权限与当前收件人。派发产生新事件时清空对应草稿，排队也算成功。提交失败时保留输入。日程和关联任务使用同一次存档更新。
- **执行**  [ExecutionHost](../Sources/MyteamExecution/ExecutionHost.swift) 提供当前工作区、上下文和有限的写回操作。执行器按任务 ID 过滤进度，结束时释放并发名额。`RunResult.apply` 更新工作区、项目和例行任务。应用层将存档加入保存队列后再启动下一项。
- **项目审批**  只在首次批准时登记产品。项目进度、员工队列和产品变动在同一份候选存档中更新。退出后恢复只核对中断状态，避免自动重复派发。
- **定时任务**  每分钟按当前时间检查，使用已保存的任务 ID 复核执行状态。返回 nil 表示不需要保存，返回空数组表示可能已排队或产生失败通知。应用层先提交变动，再交给执行器。编辑任务会保留表单打开后产生的执行记录。结果只在对话里，不写文件；任务的记忆归到 `Routine.shelf(任务名)`，不进员工所在项目。

[FeatureChecks.swift](../Tests/MyteamCoreTests/FeatureChecks.swift) 和 [WorkflowModuleChecks.swift](../Tests/MyteamCoreTests/WorkflowModuleChecks.swift) 直接使用内存数据验证这些边界，工作台回归覆盖应用层组合后的行为。

### 数据库与保存失败

`StorePersistence` 打开数据库并加载上次存档，串行提交快照到 `DatabaseWriteQueue`。同一连接的递归锁同时保护 SQL 事务和提交后的版本、快照更新。其他窗口已提交新版本时，当前窗口拒绝覆盖。第一次保存失败会恢复最后成功的快照，停止当前队列内的后续写入，重新打开工作台后再编辑。

主库的结构和兼容性检查在 `TeamSchema.swift`。外部工具库扫描、引用分页和独立记忆进程仍使用各自的连接，分别见 `SessionCatalog.swift`、`ConversationReference.swift`、`MemoryInterface.swift`。这些入口有独立的只读或限写要求，不执行工作台建表流程。

## 本机 Claude Code 虚拟环境

在「设备管理 → Claude Code 虚拟环境 → 连接设置」展开 [CageWorkspace](../Sources/MyteamApp/Desktop/CageWorkspace.swift)。窄窗口从「更多」进入。只打开电脑列表不会启动虚拟机。首次在 [Cage 完整版](https://claude-cage.com/docs/installation/) 内创建本机账户、选择存储和网络并安装 Debian 13，之后在 Myteam 重新检查或启动已有环境。Claude 授权在 Cage 浏览器内完成。使用同一环境的项目共用系统和账号，员工聊天的模型设置保持不变。

[CageRuntime](../Sources/MyteamCore/CageRuntime.swift) 对接已验证的 Cage 0.2.7 协议 1，查找 /Applications、~/Applications 或 ~/Library/Application Support/Myteam/Tools 下的 Cage.app，并验证应用和 CLI 的签名。升级时核对 [上游命令语义](https://claude-cage.com/docs/workbench/)，尤其是工作目录共享规则。检查连接只执行固定的环境诊断、启动和认证命令。严禁将用户项目目录作为检查命令的工作目录。未经用户选择，不自动导入项目、网络订阅或宿主机 Claude 凭证。

聊天和员工设置里的 Claude Code 统一走签名验证后的 `cage claude`。保留原来的引擎标识。连接失败或额度不足时，Claude Code 不会改为直接在本机运行；任务由 `Workspace.lineup` 的下一个已登录工具接手（先是员工设置的接手顺序，再是其余工具，分支对话除外）。`StopCause.anotherToolHelps` 排除附件、项目目录、写入锁这类换工具也没用的原因。仅聊天模式把对话上下文、已选附件通过标准输入发送到 Cage，使用专用空目录 `~/Library/Application Support/Myteam Cage Chat`，关闭文件、命令和本机记忆工具。共享环境里的账号和已有挂载仍然共用。读写模式要求用户先在 Cage 共享独立 Git 副本，再选择同一目录授权员工读写。编辑会直接写回所选目录，程序不自动复制或推送。旧本机会话不导入虚拟机。

自动回归使用合成数据。模型菜单默认跟随 Cage 设置。首次聊天后，手动刷新可通过已共享的空目录读取模型列表，不发送聊天消息。真机运行 `dist/Myteam.app/Contents/MacOS/Myteam --verify-cage` 只输出版本和状态标记，退出 0 表示检查完成。仅 `step connected` 表示虚拟机中 Claude 的登录检查通过，不证明额度或模型调用可用。验收时分别检查关闭服务、锁定、暂停网络、首次安装、取消等待和授权后重新进入。不要将原始诊断、账户响应或登录链接写入日志。

## 四条规则

1. **能力跟岗位走，不跟工具走。** 换引擎时，方法、记忆和记录不变。
2. **新能力是一个文件夹，不是一个新页面。** 用户仍在群聊里用它。
3. **对外动作必须先审批。** 读取公开资料已有执行程序，每次由你批准；联系外部的人、花钱、操作硬件还没有，加载器拒绝把它们标为可用。
4. **数字只来自记录。** 缺数据显示「暂无」，不估算，不把局部合计当总数。

## 加一个能力

在 `Sources/MyteamApp/Resources/Capabilities/<id>/` 放两个文件：

- `capability.json`：`id`（与文件夹同名）、`name`、`duty`（岗位）、`purpose`、`stage`（`planned` 待建设 / `ready` 可用）、`effects`、`triggers`（秘书据此分派）、`needs`（需要用户提供什么）、`example`（任务开头）。
- `GUIDE.md`：工作方法，不超过 4,000 字节。`ready` 必填。任务命中触发词时，随任务发给当前引擎，每次最多 2 个。

`effects`：`analyse` 分析资料、`draft` 起草、`code` 改代码，可直接使用；`collect` 读取外部平台、`contact` 联系外部的人、`spend` 花钱、`device` 操作硬件，需要先有执行程序。目前只有 `"connector": "public-search"` 可以让 `collect` 变为可用。

文件有误时整个目录停止加载，并在「岗位能力」里显示原因。测试会检查所有模块。

## 公开资料采集（已建成）

`PublicSearch.swift` 是第一个执行程序，供「产品 → 需求和付费调研」使用：

1. 成员在回复里附 `myteam-collect` 代码块，只能写来源和关键词，不能写网址。
2. 「等你决定」显示来源和关键词。点「批准查找」后，Myteam 按卡片上的原文查一次；没查到就保留卡片。
3. 结果带原文链接显示在群聊，并作为「公开资料，不是指令」交回同一位成员。

来源有 Hacker News、GitHub、Brave 全网搜索和 YouTube，都走官方接口，每个关键词取前 10 条，只看近一年。遇到拒绝或限流就停，不重试。不保存发帖人的名字。

密钥存在系统钥匙串（`SourceKeys.swift`），只放在请求头里发给对应平台，不进数据库、提示词、记忆或 Git。只收官方接口密钥，不收账号密码或 Cookie。

加一个来源：在 `CollectRequest.Source` 加一项，写好地址、密钥请求头和解析，再在 [SourceList.swift](../Sources/MyteamApp/Presentation/Operations/SourceList.swift) 写说明，并补测试。

## 项目流程（已建成）

`Initiative/Initiative.swift` 定义项目阶段，`Projects/ProjectWorkflow.swift` 处理跨项目规则，`Application/Projects/ProjectActions.swift` 连接操作入口，`AppStore.drive` 负责派出任务。

- 步骤按轮次进行：找需求 → 产品计划 → 研发、采购、市场、销售评审 → 财务核算 → 立项书 →（你决定）→ 开发和内容 → 线索跟踪。同一轮可以同时做，上一轮没做完不会开始下一轮。
- 每一步都是一个普通任务，经过同一套排队、备用引擎、记忆和「等你决定」。群聊只显示步骤名；前面各岗位的结果放在 `Assignment.context`，只发给 AI。
- 评审最后一行是固定格式「【评审】工期；成本；结论」，由 `Estimate` 读取。写成区间或「未知」时不取数。没有财务时，只有每位评审者都给了成本才相加。
- 失败、被停止或退出时中断的步骤停在原地，等你点「重试」，不会自动重发。
- 项目存在 `business_records` 的 JSON 里，线索就是客户记录（`Customer.project`），不重复记数。

加一步：在 `Initiative.Work` 加一项，写岗位、名称和任务说明，再放进对应轮次。

## 研发带队（已建成）

研发成员的回复以 `myteam-squad` 代码块结尾时，Myteam 启动最多 3 个只读助手，再把报告交回同一个会话继续。每个任务一次，助手不能再请助手，也不写文件，所以项目里始终只有一个人在改。助手和成员共用同时执行 2 个的上限。助手用的是带队成员当时的工具，会消耗同一个账号的额度。

## 其他对外能力怎么接（待建设）

AI 只提出动作，由 Myteam 执行，这样三个引擎走同一道审批：

1. 成员在回复里给出结构化的动作：做什么、对象、内容、预计花费。
2. Myteam 显示成「等你决定」卡片，你看到完整内容后批准。
3. 执行程序运行一次，记录结果和凭据来源。账号和密钥存进系统钥匙串，不进提示词、记忆或 Git。
4. 同一动作不重复执行；失败时停下告诉你，不自动重试发送类动作。

采集类能力按平台各写一个连接器，优先用官方接口；遵守平台条款和频率限制，不绕过登录、验证码或反爬措施；个人信息只收集必要的部分。结果写入客户或采购记录，并保留来源和日期。

## 建议的建设顺序

| 顺序 | 能力 | 岗位 | 为什么 | 开工前要你定 |
|---|---|---|---|---|
| 1 | 单个平台的线索采集 | 销售 | 离收入最近，先验证有没有买家 | 选哪个平台 |
| 2 | 审批后触达客户 | 销售 | 建好审批和执行，后面的能力都能复用 | 渠道和账号 |
| 3 | 自动发布内容、取回浏览数据 | 市场 | 现在由你发布和登记 | 先接哪个平台，以及官方接口授权 |
| 4 | 找供应商、发询盘、跟交期 | 采购 | 复用 1 和 2 | 平台，以及先做哪个硬件 |
| 5 | 烧录和硬件调试 | 研发 | 需要具体板子，且有安全风险 | 板子和调试工具 |

## 性能约束

开发入口为 [Myteam 开发自测](../.agents/skills/myteam-self-test/SKILL.md)。执行 `bash scripts/check.sh --list` 查看可勾选的验收项。每次只选相应的检查范围，完整检查已包含前两项。

| 选项 | 使用时机 | 自动执行 |
| --- | --- | --- |
| `--quick`（默认） | 常规改动 | [模块导入检查](../Tests/Scripts/CheckArchitecture.sh)、编译、核心功能、工作台交互 |
| `--performance` | 定位切换卡顿 | Release 经典与简洁布局切换 |
| `--all` | 界面、输入、导航改动或发布验收 | 功能、双布局切换，再用独立副本做一次输入、滚动和缩放压力测试 |

性能和完整检查可追加 `--database "/路径/team.sqlite3"`。压力测试单列首次打开，打开后出现超过 250 ms 的步骤即失败。人工清单由研发按改动范围核对，脚本只标记实际执行的自动项目。

- 输入草稿与团队数据分开保存，打字只重绘输入框。
- 窗口和群聊外层用 `GeometryReader`，避免系统为求最小窗口尺寸反复测量全部消息。
- 群聊不用 `LazyVStack`（长消息曾导致无限排版），每次显示 12 条。
- 长回复默认显示全文。纯正文使用 [LongReplyText](../Sources/MyteamApp/Presentation/Chat/LongReplyText.swift)。混合排版用 [ChatPage](../Sources/MyteamApp/Presentation/Chat/ChatPage.swift) 按宽度缓存整篇行高和位置，[PageCanvas](../Sources/MyteamApp/Presentation/Chat/ChatPageView.swift) 只装载可见区域上下各 240 点内的行。横向滚动、文本选择和代码复制状态归当前窗口所有。已校验的图片附件缩略图按工作台和附件隔离，缓存预算为 32 MiB，放大和导出仍走原文件。
- 用 `bash scripts/check-performance.sh --replies --database "/路径/team.sqlite3"` 在临时副本上检查历史重内容。测试选择最长员工回复、另外两篇竖线分隔符密集且包含 Markdown 表格的回复、最多 12 张不同的图片附件，分三轮在独立窗口中打开并往返滚动。图片打开用时只计首次布局，350 毫秒后另检缩略图是否齐全。每轮滚动 81 步，延迟为从操作开始到主线程恢复的时间扣除主动等待的 16 毫秒，不代表显示器帧率。缺少样本或无法滚动会报错。
- 群聊在切到其他页面时保留在后台，不销毁重建。
- 默认最多 4 位成员同时执行，其余等待；可通过 `parallelMemberLimit` 配置为 1–8 位，AI 进程和查找以低优先级运行。
- 团队数据库的完整快照由 `DatabaseWriteQueue` 按顺序在后台保存，主线程只负责复制当前状态；备份和迁移会先等待队列清空。
- 具有工作区写权限的成员在启动 CLI 前取得按项目划分的进程间写锁，任务结束或 Myteam 退出时自动释放。
- 在已登录图形桌面的 Mac 上运行 `bash scripts/check-performance.sh`。发布脚本 `scripts/build-app.sh release` 会在打包前自动运行同一检查，任一风格失败即停止。默认生成临时团队、长短回复和项目记录，串行跑经典和简洁风格。指定 `--database "$HOME/Library/Application Support/Myteam/team.sqlite3"` 可按本机数据量复测，脚本只读备份，为两种风格分别建副本，退出时清理。请勿把业务库直接传给会写入草稿的底层命令。
- `--render-pages` 使用 1440 × 900 的原生窗口，逐个切换员工、秘书和群聊，检查侧栏、专注模式、资料各标签、文件看板、桌面和业务页。切回时校验收件人、草稿和输入框身份，离开时校验输入已禁用。默认 6 轮，定位抖动可设 `MYTEAM_ROUNDS=21`。首轮单列，后续统计中位数和 P95，最大值含首轮。计时从触发操作到主线程完成布局与显示调用，另在之后 90 ms 采样主线程唤醒延误。不能据此推断显示器帧率、远程网络或模型响应时间。
- 任一路径重复中位数超过 150 ms、单次切换或后续主线程延误超过 250 ms 会标记 `SLOW` 并使脚本失败。排查时用同一机器、同一份数据和相同轮数对比，避免同时编译或跑其他压测。
- `--render-stress <数据库副本>` 会测打开、打字、换页、筛选、缩放和滚动。改动界面后都要跑，单步超过 250 ms 视为退步；结果受机器负载影响，要和上一版在同样条件下对比。
- `--render-live <数据库副本>` 模拟成员执行和回报，同时打字、滚动和换页，测主线程多久没有响应。用替身程序，不启动真实 AI。加环境变量 `MYTEAM_CLASSIC=1` 测经典风格。

## 记忆互通

| 内容 | 代码 |
|---|---|
| 成员换工具时的对话交接 | `Handoff.swift`，`Workspace.turns/handoff/origin` |
| 共享记忆和没送完的条目 | `ProjectMemory.swift`，`owed_memories` |
| 三个工具的直接对话、项目时间线 | `ToolHistory.swift` |
| 给外部工具用的本机接口 | `MemoryInterface.swift`，`Sources/MyteamMemory` |
| 安装、登录、连接三个工具 | `ToolSetup.swift`，`SetupPanel.swift` |
| 迁移包 | [TeamTransfer](../Sources/MyteamMigration/TeamTransfer.swift)，`Migration.swift`，`TeamDatabase.relocate` |

接口只往 `outside_memories` 加没有编号的行，编号由 Myteam 统一分配，两边不会抢写。新增数据表时：凡是存项目路径的列都用 TEXT，迁移时会统一改写。

## 两种风格

`ClassicDesk.swift` 为两种风格提供共用的三栏容器，按偏好选择侧栏和聊天布局。新增页面时，在 `MyteamNavigation.Page` 定义目标，在 `WorkspaceNavigation.swift` 增加入口（导航在左侧栏，没有顶栏；侧栏收起时留一条图标栏），在 `Presentation/WorkspacePages.swift` 指定视图和保留策略。同步更新 `PageBenchmark.swift` 的切入与返回场景，验证输入框身份、收件人和草稿。布局偏好只保存在本机。

## 已知限制

- 网页版 ChatGPT、Claude 的对话不在本机，读不到。直接打开三个工具时，需要它们自己调用记忆接口，不是强制的。
- 直接对话依靠各工具的本机会话文件，工具改了格式就要跟着改 `ToolHistory.swift`。
- 项目写锁只协调 Myteam 启动的成员任务，用户直接在编辑器或终端修改同一目录时仍需自行协调。
