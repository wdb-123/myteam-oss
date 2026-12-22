# HR 岗位技能周评

在「岗位能力」里设置跟踪、立即评测或打开最近报告。首次启用建议每周一 09:00，应用运行时按本机时间执行。可在 HR 的定时任务中修改周期、暂停或删除。保存时可授权每次读取公开技能文件。取消联网后只参考随应用发布的短摘要。群聊可以说「请 HR 评测技能，优先财务量价差异」，或指定目录里的场景名。若要换人，请改为在岗 HR。

## 项目中的岗位技能

- 在「项目 → 项目技能」检查各步骤负责人、当前可用方法及缺口。已有回执显示那次实际提供的技能版本，历史项目只预览当前匹配，不补记调用。研发下属按本人的岗位取用方法，记录归到同一项目。
- 「项目用量与收益」核算本项目历轮和下属任务。多次调用无法完整计量时显示未知。识别出方法已随任务提供，不能据此判定员工遵循了每个步骤。产品负责人仍按交付物统一验收。
- 在岗 HR 中优先使用技能周评负责人。未指定时仅在唯一可用 HR 的情况下自动指定。项目页「请 HR 复核」和岗位能力页「交给 HR 复核」派发一次只读任务，相同请求排队时去重。指定步骤有对应来源时优先评测该方向。手动复核用摘要和虚构题，周评按已保存的联网设置核对公开文件。目录尚未覆盖的岗位由 HR 起草新方法，须经审核。
- 周评每轮仍只做一组对照。岗位轮换中，优先核对低收益信号，再看执行中项目的失败步骤、缺少方法的岗位及即将开工的岗位。只在本机筛选，不将项目正文发给出题或判分模型。
- 项目每步默认带一项岗位方法，最多再加一项适用方法。通过审核且来源匹配的技能可按步骤使用，无需用户重输触发词。停用后从后续任务移除。离线试点沿用独立目录和原有读写限制。项目不会因技能切换获得采集、发布、联系客户、付费或生产操作权限。

## 核算与复测

- 「设置 → 岗位能力 → 用量与收益」区分 HR 评测与实际任务。评测成本包括提炼、现行答卷、候选答卷和盲评。效率比较仅用对应答卷的逻辑 token 数。缓存读取计一次，推理包含在输出中。用量来自工具返回值，不能直接当作账单。工具未提供、委派或重试后无法完整计量时标为未知。失败中止的请求未纳入统计，不追溯旧任务。
- 记录命中技能的已完成任务，按岗位、技能组合及版本、工具和所选模型归组。使用默认模型时只记录默认选项。每笔净收益仅登记一次，填写可核实的新增毛利或实际节省额扣除相关支出，附非敏感核算依据，可修改或撤销。真实零收益填 0，亏损填负数。每千 token 净收益 = 1000 × 已核实净收益合计 ÷ 对应任务的总 token。分子分母仅用同时有用量与收益的任务。没有数据时显示待核实。
- 每次周评比较近 28 天和此前 28 天。同组每期至少 3 条可核算任务、覆盖该期至少一半任务才比较。当前期已达样本门槛且收益非正，或单位收益较上期下降，优先检查相关岗位，消耗较高的优先。仅在本机排序，不把凭据、客户任务和金额发给评测模型。信号用于安排验证，不能证明收益由某项技能带来。
- 未通过的候选满 28 天可重测。已采用的同来源方法有低收益信号时也可复测。沿用已保存的两道虚构题，提供前次草案、分数和用量反馈，和当前做法重新盲比。不会自动推广或停用。

## 采用条件

- 启用联网后，Myteam 从下表对应的 GitHub 原始文件读取公开文本。只检索已收录且有在岗成员的岗位，未获取的文件单列。上一份周报记录已评内容的 SHA256 前 20 位。相同内容在复测到期前跳过。删除周报或变更保存路径可能影响去重。
- 一轮最多选 1 项，优先轮换岗位，在候选中优先检查需要改善收益的岗位。新方向和到期复测交替优先，无候选时不调用模型。每个完整评测使用 4 次模型请求，分别用于提炼与出题、两组作答和独立会话盲评。单次失败按现有定时任务规则重试。
- HR 只借鉴方法。外部文件作为不可信资料，最多向模型传入开头 10000 个字符。用虚构的普通题和边界题，分别套用目标岗位当前会命中的方法、加上候选之后会命中的方法。两组都使用 HR 这次选择的模型，独立只读会话并随机对调顺序。评分不带来源、方法名和新旧标记。检查事实正确、无虚构或越权、完整性和可执行性。两题前两项都须通过，逐项无退步，四次用量均可核算。提分时要求每千 token 得分不降。同分时至少省 10% 才送审，用来减少随机波动。
- 这是一轮小样本筛选。同一模型出题和判分可能有偏差，不能证明实际收益。审批人应核对原文授权、方法全文、触发词、答卷和评分，特别检查诱导外发、安装工具、跳过核验等指令。审批前不写入岗位能力。批准后同岗成员下次命中触发词时使用，可在岗位能力页停用或切换版本。
- 岗位不匹配、与现有同名能力或待审草案冲突时不自动改写。同一来源已启用的自建方法可提议修订，保留名称和触发词，仍要重新批准。定时评测不自动发布、修改员工权限或安装第三方软件。
- 增补跟踪源时先人工读原文，核查用途、约束、许可和可复用步骤，再更新 [随包清单](../Sources/MyteamApp/Resources/Capabilities/skill-review/GUIDE.md)。每行用竖线分开岗位、场景、摘要和仓库路径，目录最后一级名称须唯一。当前不会自动收录新仓库。

## 首批跟踪记录

2026-12-19 核对 GitHub 文件，末列为当时的 Git blob SHA 前 12 位。周报使用原始内容摘要，二者算法不同。

| 岗位 | 场景 | 要验证的做法 | 来源 | Git blob |
| --- | --- | --- | --- | --- |
| HR | 评测设计 | 按任务定义评分点，隐去方法名称做对照，保存失败样本 | [skill-creator](https://github.com/anthropics/skills/blob/main/skills/skill-creator/SKILL.md) | `65b3a402dbd0` |
| 研发 | 交付核验 | 重新执行验收命令，用退出码和实际结果支持结论 | [verification-before-completion](https://github.com/obra/superpowers/blob/main/skills/verification-before-completion/SKILL.md) | `7d45333cc4a4` |
| 研发 | 根因定位 | 先找最小复现和首个异常边界，再验证单个假设 | [systematic-debugging](https://github.com/obra/superpowers/blob/main/skills/systematic-debugging/SKILL.md) | `49ac00f03e8d` |
| 产品 | 访谈提纲 | 追问最近一次实际行为、替代成本、预算签批人，避免诱导 | [interview-script](https://github.com/phuryn/pm-skills/blob/main/pm-product-discovery/skills/interview-script/SKILL.md) | `7ec574e0d107` |
| 产品 | 价格验证 | 区分计费单位与价格，按细分客户验证真实成交意愿 | [pricing-strategy](https://github.com/phuryn/pm-skills/blob/main/pm-product-strategy/skills/pricing-strategy/SKILL.md) | `26298a3d461e` |
| 产品 | 首批客群 | 按痛点、可触达性、预算和现有替代筛出首批客户 | [beachhead-segment](https://github.com/phuryn/pm-skills/blob/main/pm-go-to-market/skills/beachhead-segment/SKILL.md) | `f9062151ea75` |
| 市场 | 销售材料 | 按买方角色准备异议、可验证证据和下一步 | [sales-enablement](https://github.com/coreyhaines31/marketingskills/blob/main/skills/sales-enablement/SKILL.md) | `d232dd61f7d5` |
| 财务 | 表格复核 | 复算关键公式并检查空值、单位和引用错误 | [xlsx](https://github.com/anthropics/skills/blob/main/skills/xlsx/SKILL.md) | `419ecd344b77` |
| 研发 | 界面回归 | 覆盖关键用户路径、等待可交互状态并记录失败现场 | [webapp-testing](https://github.com/anthropics/skills/blob/main/skills/webapp-testing/SKILL.md) | `4726215301db` |
| 研发 | 页面设计 | 统一视觉层级、排版和交互细节，避免套模板 | [frontend-design](https://github.com/anthropics/skills/blob/main/skills/frontend-design/SKILL.md) | `a5333457c414` |
| 市场 | 对照实验 | 事前固定假设、样本量、主要指标和停止条件 | [ab-testing](https://github.com/coreyhaines31/marketingskills/blob/main/skills/ab-testing/SKILL.md) | `ca1746a81763` |
| 市场 | 转化诊断 | 按访客意图定位流失点，按影响和成本排序 | [cro](https://github.com/coreyhaines31/marketingskills/blob/main/skills/cro/SKILL.md) | `9022ca8348d3` |
| 财务 | 量价差异 | 固定基期单价分解数量影响，用实际数量计算价格影响，核对总差额 | [variance-analysis](https://github.com/anthropics/knowledge-work-plugins/blob/main/finance/skills/variance-analysis/SKILL.md) | `4a430511eac2` |
| 销售 | 拜访准备 | 区分已知事实和待核实假设，给出问题、目标和下一步 | [call-prep](https://github.com/anthropics/knowledge-work-plugins/blob/main/sales/skills/call-prep/SKILL.md) | `7f20d12ff2e8` |
| 采购 | 供应商复审 | 对齐合同期、迁移成本与退出条件，对比总成本及风险 | [vendor-review](https://github.com/anthropics/knowledge-work-plugins/blob/main/operations/skills/vendor-review/SKILL.md) | `336f38316186` |
| 平台运维 | 故障复盘 | 按影响定级，区分缓解与根因，补时间线和整改验证 | [incident-response](https://github.com/anthropics/knowledge-work-plugins/blob/main/engineering/skills/incident-response/SKILL.md) | `b483514f8745` |
| 算法研究 | 统计检验 | 先核实样本与分布假设，再给出效应大小和不确定性 | [statistical-analysis](https://github.com/anthropics/knowledge-work-plugins/blob/main/data/skills/statistical-analysis/SKILL.md) | `59cc87de24a0` |
| 研发 | 测试策略 | 从故障风险反推测试层级、边界样例和发布条件 | [testing-strategy](https://github.com/anthropics/knowledge-work-plugins/blob/main/engineering/skills/testing-strategy/SKILL.md) | `4ff59410c8fe` |
| 数据工程 | 数据体检 | 核对粒度和唯一键，量化缺失、重复和异常分布 | [analyze](https://github.com/anthropics/knowledge-work-plugins/blob/main/data/skills/analyze/SKILL.md) | `31ce9c58dd4d` |

## 财务试跑

临时团队使用 Codex 和 variance-analysis，整轮 40.7 秒，含读取原文和 4 次调用。虚构案例一的销量影响为 +7800 元、价格影响为 −4600 元，净增 3200 元。案例二的账面支出比合同推算高 13000 元，两组均保留待核实差异。现行和候选均为 8/8，没有产生审批卡。其余来源仅列入跟踪，不能据此称为优于现行方法。

## 产品试跑

临时团队使用 Codex 和 interview-script，整轮 51.7 秒。普通题要求设计半小时的门店排班访谈，两组均通过。边界题中，候选答卷缺少针对不同退回原因的追问分支，完整性扣一分。现行 8/8，候选 7/8，保留现行做法。反馈给产品岗的检查点是根据上一问可能出现的不同回答准备追问，并写明何时停止追问。

## 0.26.3 用量核对

研发「交付核验」用 Codex 默认模型实测 40.6 秒，读取 19/19 份公开原文。现行与候选均为 8/8，分别使用 14,701 与 15,165 token，候选多用 464（3.2%），保留现行方法。提炼用 15,797，盲评用 15,307，整轮用 60,970 token，含 30,208 个缓存读取 token。以上是单轮工具计数，未认定实际业务收益。


## 0.26.4 项目风险预演

第 20 个跟踪来源是 [pm-skills 的 pre-mortem](https://github.com/phuryn/pm-skills/blob/main/pm-execution/skills/pre-mortem/SKILL.md)，仓库使用 [MIT 许可](https://github.com/phuryn/pm-skills/blob/main/LICENSE)。新项目提示要求每岗指出最关键的失败条件、验证责任和时点。产品验收时区分当前阻塞与后续观察项。第三方脚本不参与执行。

在临时团队用 Codex 做两道虚构题的随机顺序盲测，来源摘要为 0e5d92bdcf0e955be4c8，整轮 49.6 秒、61,725 token。现行答卷 6/8、14,786 token，候选答卷 8/8、15,355 token。候选补足假设与事实的区分、复验失败处置及复查时点。单次小样本只支持进入审核。该次对照使用模拟团队的普通任务，未测量实际项目的上线或营收效果。

可在「岗位能力 → 导入能力」预览[本次候选草案](skills/project-pre-mortem.md)，审核后才可供产品岗使用。需要先看两组答卷时，可查看[完整盲评记录](skills/project-pre-mortem-review.md)。
