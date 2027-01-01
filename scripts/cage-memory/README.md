# Cage 独立窗口接入 Myteam

## 推荐用自动接入
Myteam 0.27.59 起，在「工作桌面 → SSH 主机」开启「自动接入独立 Cage Claude」。保持 Myteam 和 Cage 运行。每个已初始化账号使用同一份用户级工具配置，新增账号登录后约一分钟内自动接入。新项目只需在 Cage 共享，再从该目录新开会话。输入 `/mcp` 检查 myteam。使用 SSH 还需开启全员共享或已有项目授权。

桥接宿主跟随 Mac 应用运行。每次调用按 Cage 当前挂载列表选择最深层的共享目录。不会自动共享其他 Mac 文件夹。关闭时停止托管服务，若虚拟机在线会移除自动注册项。手动配置和同名第三方配置保留，可能优先于托管配置。

## 单项目手动安装（可选）

用于 Mac 上已加入 Myteam、也已共享给 Cage 的同一 Git 项目。安装仅绑定一个项目和一个 Cage Claude 账号。请在独立窗口的目标项目中确认账号使用的 Linux 环境变量 `CLAUDE_CONFIG_DIR`。Mac 上无需安装 Claude Code。

[图解连接](https://myteam.sale/guide.html#memory) · [Agent 下载和验收清单](https://myteam.sale/agent.txt)

在 Mac 终端运行以下命令。替换源码目录、项目根目录和目标账号的配置目录。安装、更新和移除时都需要 Cage 正在运行。

```sh
src='/path/to/myteam-oss-0.27.59'
project='/path/to/your-git-project'
config='/home/<用户>/.local/share/workbench/claude-accounts/<账号目录>/config'
/usr/bin/python3 -I "$src/scripts/cage-memory/install.py" "$project" "$config"
```

在该项目新开 Claude Code 对话，用 `/mcp` 检查 `myteam`。接手时按任务关键词查 `myteam_recall`，需要原文时再查 `myteam_conversation`。完成关键步骤后用 `myteam_remember` 写简短进度。在 Myteam 里发任务时使用员工默认工具，保持 Cage 已登录、项目已共享、Cursor 已信任该目录。独立对话和 Myteam 员工任务有各自的会话与授权，独立窗口不会自动派发任务。

## 共用 Mac SSH

在独立 Claude Code 窗口中，打开已配对的共享项目。可直接指定「使用 myteam_ssh，先 inspect 核对 user@host，再 exec 执行 whoami 和 hostname」。远程桌面配对密钥只用于桌面服务，请使用 Mac 上已经能执行命令的 SSH 账号。无需将私钥复制到虚拟机。

若 macOS 拒绝后台服务打开桌面项目中的通知目录，桥接会在已运行的 Cage 内监听同一共享项目的签名通知。Mac 仍逐条验证配对并使用本机 SSH。若从旧版升级，按上方命令为原项目、原账号更新桥接，再连续执行两次 inspect 核对连接。只看到工具列表不能证明请求已送达。


打开「工作桌面 → SSH 主机 → 全员共用 Mac SSH（含秘书和新项目）」后，Myteam 中的秘书和员工可在新旧项目使用 Mac SSH，本地只读也能按远端账号权限写入。独立 Cage 窗口可选自动接入或手动项目桥接。密钥保留在 Mac，远端命令可访问 SSH 账号在工程以外的文件。只在信任这些项目和工具时启用。未开启时沿用下方项目配置。

- 先用 `myteam_ssh` 的 `list` 查看本机 SSH 别名。别名列表来自主配置中的具体 Host，未枚举 Include 文件和通配符，实际连接由 OpenSSH 解析。可直接传别名或 `user@host:port` 作为 `id`。用 `inspect` 核对账号、主机名和 NVIDIA 显卡。主机指纹和非交互密钥登录仍由 Mac 校验。
- 用 `exec` 在远端登录目录执行命令，无需 Git 工程。终端使用远端 /usr/bin/python3 和 POSIX shell。交接时保留相同的 id 和 job。已安装的 Cage 工具清单若缺少 `myteam_ssh`，按上文更新桥接。
- 关闭共用后，后续请求仅能使用项目配置，已运行的远程进程不受影响。仅移除固定工程不影响共用 SSH 直连。

## 按项目固定 SSH 工程

1. 在 Mac 上先确认目标主机及跳板机指纹，确认能用密钥登录。打开 Myteam 的「工作桌面 → SSH 主机 → 添加主机」。选择员工绑定的项目，填写名称、SSH 地址、预期主机名。可填写 Mac 的跳板别名、远端工程目录和需要核对的 TCP 端口。使用跳板时请明确填写，端口检查发生在目标机上。
2. 仅填写主机信息会授权此项目的工具调用固定检查。Codex 和 Cursor 复用 Myteam 本机接口，Cursor 需已授权 Myteam 工具。独立 Cage 窗口需要将同一 Git 项目共享到虚拟机。首次添加主机时，按上文运行或更新这个项目的桥接，重新打开独立对话以刷新工具清单。
3. 需要接手旧任务时，在 Myteam 输入 `/find` 加会话标题，按项目与轮数选用原会话。可以要求员工「请核对上次对话的工程和现有版本，列出已确认与待核实的事项，不操作设备」。Cage 员工接收所选历史的有限摘录。新任务使用单独的 SSH 工具清单，不因 SSH 授权开放 Bash 或独立窗口的记忆写入。
4. `myteam_ssh` 的 `list` 在关闭共用时只列出当前项目的主机。传入 `inspect` 和返回的 ID 可通过 SSH 核对连接。开发操作也逐次登录并验证身份。目标主机名及用户不符会停止。工程 HEAD 只说明当前提交，不能确认工作树干净或部署版本。TCP 监听不能证明服务健康。inspect 不连接被检查的端口。命令执行使用单独的 exec 操作。最近一次 Agent 检查结果保存在 Mac 本机。
5. 在「SSH 主机」点「撤销」后，使用该配置 ID 的后续请求会被拒绝。已开始的检查可能继续到结束或超时。撤销不移除 Mac 的 SSH 配置、独立的其他工具权限或已经保存的对话。

## 数据范围与回退

- 安装器在当前 Mac 用户的 LaunchAgents 中注册 `local.myteam.cage-memory.<项目标识>`，在虚拟机中用 Claude Code 的 local 范围注册 `myteam`。已打开的会话可能要新开对话才会加载配置。升级工具清单后重新安装。
- Mac 端运行已安装的 `myteam-memory`。独立窗口可读取本项目可见的共享笔记、公司已批准的共享内容和项目会话记录，写入的项目笔记会进入员工共享记忆。只给可信的项目和账号安装。同一虚拟机用户可使用这个连接。共享项目目录中的临时文件仅用于签名唤醒，正文走 Cage 标准输入输出，不开放 TCP 端口，不挂载团队数据库或 Mac 的 Codex 记忆目录。
- 移除时，在原路径和同一账号下运行以下命令。保留已写入的共享记忆和员工配置。

```sh
/usr/bin/python3 -I "$src/scripts/cage-memory/install.py" "$project" "$config" --remove
```

## 直接在真实工程接力

在「工作桌面 → SSH 主机 → 编辑」填写远端 Git 根目录，选择「真实工程读写」或「真实工程读写 + SSH 终端」。配置按项目与主机生效。Codex、Cage Claude 和 Cursor 使用同一个账号和远程工程。查看 list 返回的权限可确认本次接入情况。旧授权的副本不自动写回，draftDiff 可以核对旧补丁。

- tree 列出 Git 已跟踪文件和未忽略的新文件。read 和 edit 按相对路径操作真实文本文件，可编辑配置、构建脚本、源码及文档。edit 使用 before 和 after 替换唯一原文，新建文件时 before 为空。既有文件可附带 read 返回的文件摘要 revision。
- diff 对照 HEAD 显示真实工作区变更，指定新文件可查看其新增内容。test 可在现有 Python 或 C++ 源码上运行离线测试。直接写入工作树后，其他工具可立即读回，不需要复制文件。
- exec 使用远端 SSH 账号执行单次非交互式 /bin/sh 命令。起始目录为授权工程，能访问账号可访问的其他目录。每次命令独立，环境和当前目录不会跨调用保留。约 3 秒内完成直接显示结果，否则返回后台任务号。命令本身不限时。终端命令可改变真实文件及进程，只应按用户当前任务使用。
- 需要收回终端权限时改选「真实工程读写」。需要停止真实写入时选择「工程副本」或撤销主机。撤销不会回滚先前已执行的更改。

## 在远端副本开发

1. 在「工作桌面 → SSH 主机 → 编辑」填写已经信任的 Git 工程绝对路径，选择「工程副本」。原授权仍保持原范围。界面也可以只选一个 Python 文件，或留空只检查主机。升级后按上文更新已共享项目的 Cage 桥接，并重新连接工具。
2. 工程模式允许项目 AI 读取已跟踪的 Python、C 和 C++ 文本源码及工作区里尚未提交的对应修改，跳过符号链接、隐藏路径和部分常见凭证文件名。请只授权适合提供给模型的工程。工程源码总量上限 128 MiB，超大文件自动按 12000 字符分页。单次 MCP 请求需小于 256 KiB，大改动请分段提交。
3. 选中之前的对话，说明目标和禁止事项。员工调用 myteam_ssh 的 list、inspect、tree，核实工程和副本。read 指定 path。tree、read、diff 返回 nextOffset 时以该值传 offset 继续，分页时对照 revision。edit 提交 path、唯一 before、替换文本 after 与最新 revision。创建文件使用空 before。每次写入后更新版本，冲突先重读。不同工具可同时读同一份快照。diff 支持单文件或整个工程。
4. 远端 ~/.myteam-dev 下按授权 ID 和根目录存储修改。原工程不写入，不运行项目构建脚本、不启动服务或设备。现场原件与副本同时发生修改时，工具会拒绝合并，请保留旧副本并重新授权。撤销后原有副本和聊天保留。
5. Python test 传 path、revision 和包含顶层 assert 的 test 代码，直接使用 candidate、np 和 time，可从工程快照导入普通 Python 模块。需要 Linux、/usr/bin/python3（3.10+）、系统 NumPy 和 libseccomp。
6. C++ test 传 revision 和 sources 数组，例如 ["offline/timing.cpp", "offline/test_timing.cpp"]。只允许相对路径，头文件无需列入。使用系统 G++ C++17 静态链接，需提供 main。最多 64 个编译单元，编译上限 40 秒。无需指定命令或编译参数。测试进程在系统调用白名单下运行，依赖 Linux seccomp 通知支持。适用于离线标准库单元测试，不支持自定义构建脚本、硬件依赖和实机部署。只授权信任的源码，编译器读取系统头文件及临时源码，运行测试程序的限制不等同于编译器隔离。

## 离线回归

```sh
swift build --product myteam-memory
python3 -I scripts/cage-memory/check.py
```

使用 .build 下的一次性数据库验证三个工具之间的记忆读写、项目范围限制，以及模拟远端的副本读写、版本冲突和链接拒绝。此检查无需运行虚拟机，也不请求模型。

### SSH 后台任务

- 用 start 提交 command、唯一 job 和可选 label。exec 同样支持 job。断线后先 jobs 查原编号，再 logs 续读，重发相同编号和相同命令只返回原任务。jobs 每页 60 项，offset 按条。保留运行进程在前台，勿自行加 & 或 nohup。
- logs 传 job。省略 offset 读末尾，0 从头读，之后传 nextOffset（字节），wait 可等 0–10 秒。stdout 和 stderr 合并，程序应主动刷新输出。每页至多 32 KiB。远端 ~/.myteam-dev 下按主机授权和工程分开，每项轮转两段各 4 MiB，truncated 表示跳过旧数据。任务元数据和日志留在远端，避免输出凭证。
- takeover 传 job 和可选 note，更新工具归属及最近十次交接记录。stop 由当前接手工具或主机管理窗口发起，终止该命令的进程组。交接不转移交互式 stdin。撤销授权关闭后续查询，需停止的任务应先停止。
- 关闭窗口、Mac 断网不终止任务。远端重启、系统清退会话或监控进程崩溃后，interrupted 需要核实实际进程和产物，不自动重跑。独立的隔离 test 仍用于短测试，长构建通过 SSH 终端执行。
