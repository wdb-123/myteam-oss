# 全双工对话：现状、问题与改进方案

> 调研日期 2026-12-28，基于 origin/main 2706375（0.27.35）。实时库只读查询，统计区间 2026-12-15 至 12-28。

用户的原话：「现在的全双工系统很差劲」「我还没说完呢就执行了」「每次都是单轮的」。

## 一、现状：0.27.2 之后的实现

| 环节 | 实现 | 位置 |
|---|---|---|
| 连发合并 | 新任务启动前，如果老板还在给这位员工打字（草稿非空，且 2 秒内有按键），就等一会，最长 8 秒。等待期间新发的话并进这条任务（`fold`）。 | `RunCoordinator.start`、`AppStore.holdsLaunch`、`Workspace.fold` |
| 补充排队 | 员工运行时，直接发给 TA（本人对话或 @TA）的纯文字合成「排队中 · 补充 N 条」，可编辑、撤回，这一轮结束后作为一条发出。 | `Workspace+Followups.swift`（`join`、`revise`、`bundleText`），`Workspace+Assignments.swift` 第 150 行附近 |
| 边执行边吸收 | 只有 Claude Code 用 `--input-format stream-json --replay-user-messages` 启动，stdin 保持打开。`LiveFeed` 把补充写进 stdin，看到回显就确认送达，并把这些话移出补充。 | `LiveInput.swift`、`AgentClient.swift:431`（`streamsInput = engine == .claude && …`）、`AgentAdapter.swift:337` |
| 插话并改方向 | 停掉当前这一轮，补充排到最前，并注明「上一轮被叫停」，马上重来，尽量续接同一会话。 | `ExecutionActions.redirect`、`Workspace.redirect`、`RunCoordinator.redirect` |
| 手机 | `remoteDispatch` 走同一套 `plan` 和 `submit`。手机端没有停止、改方向和编辑补充。 | `RemoteDispatch.swift`、`RemoteControl.swift` |
| 秘书 | 群聊里不带 @ 的话先按关键词路由，拿不准时调用模型推荐（`suggestRoute`），由老板确认。推荐期间和待确认期间，`send()` 直接 return。 | `ChatRouting.swift` |

## 二、问题和证据

### 1. 连发合并实际上从没生效（主因）

`holdsLaunch` 只在任务的 Task 刚开始时检查一次：草稿非空，且 2 秒内打过字。但 `send()` 会先清空草稿，Task 在下一个主线程时机就开始了，前后不到 1 毫秒。没有人能在这么短的时间里开始打下一句，所以条件几乎永远不成立，第一条马上派出。自测之所以能过，是因为它在 `send()` 之后同步写入了下一句草稿（`TeamRunChecks.swift`「A quick burst…」）。

实时库的数据：

- 165 条老板消息中，间隔 ≤ 90 秒的连发有 20 组，共 52 条。
- 其中 18 组可以对上运行记录，**18 组的第一条都在发送后 0.1 到 0.3 秒启动**（中位数 0.13 秒），全部早于第二条。
- `employee_history` 中「连续发来的话合成一条任务」**出现 0 次**。
- 典型例子：
  - 12-25 06:03，发给 Cursor：「你看看如果我要启动右臂的模型评测要怎么做呢？」，10 秒后又发「说错了 左臂的」。两条各跑一轮。
  - 12-27 11:15，发「统一」，9 秒后改成「同意」。
  - 12-26 15:07，问「右臂为什么经常卡死在槽位上方」，22 秒后补一句「是因为 codex 写的防御性代码吗？」。
- 连发的间隔分布：4、9、10、14、19、21、22、29 秒……打一句补充通常要 5 到 20 秒。

### 2. Codex 和 Cursor 完全不能中途收消息，只能排到下一轮

- 运行记录按工具统计：Codex 210 次（最多），Claude Code 87 次，Cursor 64 次。
- 可以边做边吸收的只有 Claude Code。Codex 和 Cursor 收到的补充一律排到这一轮结束后，也就是用户说的「每次都是单轮」。
- 最明显的证据：12-28 09:30，CTO 用 Cursor 时，老板 16 秒内连发了 4 次「删掉」，全部进了「等当前任务结束后一并发出」。老板看不到任何反应，只好一直重发。
- 补充的历史记录：排队 11 次（含「并入待发」3 次），送进正在运行的那一轮 4 次（都是 Claude）。

### 3. 「插话并改方向」没人用，老板用「停止 + 重发」代替

- 「老板插话改方向」的记录**有 0 条**。
- 12-27 到 12-28，有 5 次是 Claude Code 任务被停止，25 到 51 秒后原样重发同一句话，其中 3 次重发后又被停掉。这就是手动的「改方向」。按钮藏在运行中卡片的第三个位置，老板没发现，或者觉得它和停止没有区别。

### 4. 手机发给忙碌员工会报错，而且送不进去（已在本分支修复）

`remoteDispatch` 在 `submit` 返回空数组时报「没能交给 X，请回 Mac 上看一下」。但员工忙时 `submit` 本来就返回空，因为话已经并入补充或排进队列，并且已经保存。结果是：

- 手机显示失败，但话其实存好了，老板会重发，导致重复。
- 没有调用 `start`，正在运行的 Claude 不会收到这条补充，即使它能读 stdin。

### 5. Claude 的实时输入有几处会悄悄失效

- `LiveFeed` 规定：工具 20 秒内一个事件都没输出，就关闭 stdin。Claude 在 Cage 里冷启动慢，或者 MCP 加载久，都会让这一轮之后完全收不到补充。12-27 阿研的「同意」先进了排队，后来才送达，与这条规则吻合（未逐条核对日志）。
- 送达确认靠回显文本的精确匹配。文本被改写或截断时得不到确认，补充会在这一轮结束后再发一次。
- **真实 Claude Code 是在这一轮中途读取 stdin 消息，还是等这一轮结束后作为下一轮处理，官方没有文档。** 社区资料倾向于后者（在这一轮的边界处理）。自测用的是替身脚本，没有验证真实行为。如果确实在这一轮结束后才读，「已送达，正在处理」的说法就过于乐观了。

### 6. 秘书分派：不算太快，但有两个盲点

- 155 条直接发给员工，只有 9 条由秘书或规则路由。按当前用法，连发问题主要出在员工本人的对话里，不是秘书。
- 盲点一：群聊里不带 @ 的补充（比如「说错了，左臂」）不会进刚才那位员工的补充（`joinsBundle` 要求收件人是 TA 或者 @TA），而是重新路由，可能落到别人身上，或者被要求澄清。
- 盲点二：秘书推荐期间（`routingJob`）和等待确认期间（`plan`），按发送没有任何提示，草稿留在输入框。老板以为已经发出，又不知道为什么没反应。

## 三、各工具中途收消息的能力（本机实测版本）

| 工具（本机版本） | 这一轮进行中追加输入 | 中断 | 续接 | Myteam 现状 |
|---|---|---|---|---|
| Claude Code（Cage 内） | `--input-format stream-json` 可以在 stdin 持续写入 user 消息，配合 `--replay-user-messages` 回显。官方没有文档说明是在这一轮中途注入，还是排到这一轮的边界。 | 发 SIGINT，或 SDK 的 interrupt 控制消息 | `--resume <id>` | 已接入，有 20 秒静默关闭和回显匹配两处脆弱点 |
| Codex CLI 0.180.0-alpha | **app-server v2 协议有 `turn/steer`**，参数为 `threadId`、`expectedTurnId`、`input[]`，返回 `turnId`，专门用来在这一轮进行中追加输入。另有 `turn/interrupt`。还有 `codex queue --thread <id> --message`，把消息排进已有会话（面向 daemon 或 TUI 会话，对 `exec` 进程是否有效未验证）。 | `turn/interrupt` | `codex exec resume`，或 app-server 的 thread | 用的是 `codex exec --json` 单发，**完全不能中途收消息** |
| Cursor Agent 2026.12.23 | `-p` 模式没有 input-format 和 stdin 流，只能一次性输入。`agent persist` 是交互式 PTY 会话，不适合程序化接入。 | 只能杀进程 | `--resume <chatId>` | 只能排队，或者停下后带上新话续接 |

其他产品处理「我还没说完」的常见做法：

- **静默窗口或防抖**：发送后等 1 到 3 秒，或者用户还在输入时一直等（输入法未上屏也算在输入）。
- **合并连发**：开始前收到的几句合成一条。
- **边执行边吸收**：Claude Code 和 Codex 的 TUI 都支持在这一轮里排队或直接引导（steer），在下一个工具调用的边界注入。
- **可撤回的发送**：开始前显示「即将开始 · 撤回 / 立即开始」。
- **纠错词识别**：短时间内出现「说错了 / 不对 / 改成」，自动按改方向处理。

## 四、推荐方案（分阶段）

### 阶段 0：已在本分支实现（改动小、风险低）

1. **发送后的静默窗口**：老板刚发出的直接任务等 2.5 秒再启动。期间开始打字就一直等，直到停手 2 秒，最长 15 秒（原来是 8 秒）。这几句会自动合成一条。
   - 不等的情况：补充、改方向后的重来、排队中的任务、日常任务、员工自己派生的任务、对话分支。判断依据是：这条任务的派发事件前面紧挨着老板消息，且消息时间在 2.5 秒内。
   - 文件：`AppStore.swift`（`holdsLaunch`）、`ExecutionHost.swift`（签名改为传 `Run`）、`RunCoordinator.swift`（`holdLimit`）。
2. **状态提示**：等待期间，任务卡片显示「等你说完」，取代「运行中」。文件：`TaskControls.swift`、`ExecutionActions.swift`（`holding`）。
3. **修复手机发给忙碌员工报错**：员工忙时视为已收下，并调用 `start`，让 Claude 的实时输入能拿到这条补充。文件：`RemoteDispatch.swift`。
4. 自测（`TeamRunChecks.verifyFollowups`）新增两项：
   - 发出后 1 秒内不打字直接补一句，仍然合成一条。
   - 手机给正在运行的 Claude 补充时，收下而不报错，补充送进当前这一轮，不再多跑一轮。

代价：每条直接任务的启动多出 2.5 秒。员工一轮通常要几十秒到几分钟，用户的诉求也明确是「别急着执行」，这个代价值得。需要时可以把 `launchGrace` 改成设置项。

### 阶段 1：让「插话」看得见、用得上（建议下一步，1 到 2 天）

- **等待期间可操作**：「等你说完」旁边放「立即开始」和「撤回」两个按钮。文件：`TaskControls.swift`。验证：在 `TeamRunChecks` 里点「立即开始」，确认马上启动。
- **纠错词自动改方向**：工具不能中途收消息（Codex、Cursor）、这一轮刚开始不到 60 秒、补充里出现「说错了 / 不对 / 改成 / 别 / 不是…是…」时，直接按「插话并改方向」处理，并提示可以撤销。文件：`Workspace+Followups.swift`（判定）、`ExecutionActions.swift`（触发）。风险：误判会打断正常的工作，所以只在开头这段时间、只对不能中途收消息的工具启用。验证：替身工具测 Codex 场景。
- **群聊里的补充跟着上一位收件人走**：老板在群聊 @ 某人后 2 分钟内，不带 @ 的短句默认进 TA 的补充，输入框上方显示「补充给 @TA」，可以改。文件：`Workspace+Assignments.swift`（`addressed`）、`ChatRouting.swift`。风险：老板本想发给秘书。用提示条加 Esc 取消来缓解。
- **秘书推荐或等待确认时，按发送要有反馈**：提示「秘书正在推荐负责人，稍等或按 Esc 取消」，或者把这句话并进待确认的方案。文件：`ChatRouting.swift`（`send()` 开头的 guard）。
- **手机端**：运行中的任务支持停止和改方向，补充可以撤回。文件：`RemoteControl.swift`、`iPhone/`。

### 阶段 2：Codex 真正支持中途收消息（收益最大、改动最大，约 1 周）

- 为 Codex 员工新增 app-server 运行方式：启动 `codex app-server`（stdio JSON-RPC），依次 `thread/start` 或 `thread/resume` → `turn/start`，有补充时发 `turn/steer(expectedTurnId=当前这一轮)`，收到 `turn/completed` 就结束。`LiveInput` 复用现有接口：`open` 和 `offer` 不变，确认改为看 `turn/steer` 的响应。
- 文件：新增 `MyteamCore/CodexAppServer.swift`；`AgentAdapter.swift` 和 `AgentClient.swift` 增加分支，`exec` 作为回退；`RunCoordinator` 不用改。
- 风险：
  - 协议标注为实验性，版本升级可能不兼容。启动时读 `generate-json-schema` 检查 `turn/steer` 是否存在，不存在就回退到 `exec`。
  - 审批、沙箱、额度和 token 计量要重新对齐，事件格式与 `exec --json` 不同，进度解析（`engine.steps`）需要适配。
  - 进程改成长驻，退出和清理逻辑要重写。
- 验证：
  1. 替身 app-server 脚本（与 Claude 替身同样的做法），覆盖送达、拒绝（turn 不匹配）、中断和续接。
  2. 用真实 Codex 跑一次只读小任务，中途 steer，核对回答是否用上了补充。
  3. 跑 `check.sh --changed`。对外发版前跑 `--all`。

### 阶段 2b：把 Claude 的实时输入做稳（约半天，可与阶段 2 并行）

- 先实测：在 Cage 里用真实 `claude -p --input-format stream-json` 跑一个约 60 秒、有多次工具调用的任务，第 10 秒写入补充，看回显和处理时间点是在这一轮中途还是结束后。根据结果修改提示文案（「已送达，正在处理」还是「已送达，这一步做完就看」）。
- 20 秒静默关闭改为以收到 `system/init` 事件为准，或者延长到 60 秒。文件：`LiveInput.swift`（`quiet`）、`AgentClient.swift:512`。
- 回显确认改为匹配消息的 uuid（SDK 支持给 user 消息设置 uuid），不再比对全文。

### 阶段 3：Cursor（低优先级）

Cursor 不能中途收消息。可行的办法只有「早停续接」：这一轮开始不到 45 秒、还没写文件时收到补充，就自动停下，带上合并后的话 `--resume` 重来。其他时间照常排队，并在员工卡片上提示「Cursor 只能每轮结束后看补充，需要边做边聊请换 Claude 或 Codex」。文件：`Workspace+Followups.swift`、`ExecutionActions.swift`。

## 五、验证记录（本分支）

见 PR 描述。实测命令为 `bash scripts/check.sh --changed`。
