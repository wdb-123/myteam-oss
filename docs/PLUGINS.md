# 插件

工作台、项目、文件看板是核心。其他页面都是插件，在「更多 → 插件市场」安装或卸载。

| 插件 | 标识 | 提供 |
|---|---|---|
| 文献 | `research-library` | 文献页面、对话里的论文按钮、手机端文献库 |
| 公司信息 | `company-info` | 共享记忆、原始记录和权限的管理页面，在「更多」里 |
| 设备管理 | `computers` | VNC 远程电脑、设备运维、员工工作桌面、`/desktop` |
| 公司经营 | `business` | 客户和线索雷达、运营中心、宣发中心 |

内置插件也是标准插件文件夹，在 `Sources/MyteamApp/Resources/Plugins/<标识>`：名称、版本、说明读 `.claude-plugin/plugin.json`，技能放在 `skills/`。公司信息带 `/company-info:recall`（查共享记忆），设备管理带 `/computers:check`（核对设备）。页面是 Myteam 的原生界面，随应用编译，装进 Claude Code 或 Codex 时只有技能可用。

## 规则

- 卸载只移除入口、页面、命令和定时任务，**不删除记录**。重新安装后恢复。
- 有任务在执行时拒绝卸载（`busy`）。卸载前先关闭连接（`stop`），这里不能删数据。
- 打开未安装插件的页面会转到插件市场，不会报错或显示空白。
- 核心代码不直接写插件的页面、菜单或定时器，只通过 `WorkspacePlugin` 调用。核心里需要判断某项能力时用 `store.has(插件.id)`。

## 新增一个内置插件

1. 在 `Sources/MyteamNavigation` 的 `Page` 里加页面标识。
2. 在 `Sources/MyteamApp/Plugins/` 新建一个文件，实现 `WorkspacePlugin`：页面、`body`，清单用 `PluginManifest(builtIn:)` 读取 `Resources/Plugins/<标识>/.claude-plugin/plugin.json`，按需实现 `commands`、`busy`、`stop`、`tick`。
3. 加进 `PluginCatalog.all`。导航、市场、卸载和自测会自动带上它。

内置插件的代码随应用一起发布，卸载是停用并移除入口，不会减小安装包。

## 外部插件

格式就是 Claude Code 和 Codex 的插件格式，Myteam 没有自己的清单或字段。同一个文件夹可以装进三个工具。在「插件市场 → 从文件夹安装…」选择插件文件夹，确认权限后安装。再次选择同名插件就是更新。

完整示例在 [examples/plugins/quick-notes](../examples/plugins/quick-notes)，可以复制后修改。

```
my-plugin/
  .claude-plugin/plugin.json   Claude Code 清单，只有 name 必填
  .codex-plugin/plugin.json    Codex 清单，要装进 Codex 时写
  .codex-plugin/mcp.json       Codex 用的 MCP 服务
  .mcp.json                    Claude Code 用的 MCP 服务
  skills/<技能>/SKILL.md        技能
```

### 读取规则

| 内容 | 来源 |
|---|---|
| 清单 | 依次找 `.claude-plugin/plugin.json`、`.codex-plugin/plugin.json`、根目录 `plugin.json`（Agent Plugins 通用格式，要有 `$schema`）。没有清单时按 Claude Code 的规则用文件夹名 |
| 名称和图标 | `displayName`、`icon`，没有时用 Codex 的 `interface.displayName`、`logo`、`composerIcon` |
| MCP 服务 | Claude Code：`.mcp.json` 加上清单的 `mcpServers`，同名的以清单为准。Codex：清单的 `mcpServers`，没写才读 `.mcp.json`。通用格式：`mcp.json`。只运行本机的 stdio 服务 |
| 技能 | `skills/*/SKILL.md`、`commands/*.md`、清单里的 `skills` 和 `commands`，或根目录的 `SKILL.md` |
| 设置 | Claude Code 的 `userConfig`。`sensitive` 的值存进 macOS 钥匙串 |
| 插件目录 | 选中含 `.claude-plugin/marketplace.json` 或 `.agents/plugins/marketplace.json` 的文件夹时，先列出其中的本机插件 |

- 不认识的清单字段会忽略，和两家一致。`userConfig` 里的选项按官方规则严格检查。
- `command`、`args`、`env`、`cwd` 支持 `${CLAUDE_PLUGIN_ROOT}`、`${CLAUDE_PLUGIN_DATA}`、`${PLUGIN_ROOT}`、`${PLUGIN_DATA}` 和 `${user_config.名称}`。通用格式只替换 `PLUGIN_ROOT` 和 `PLUGIN_DATA`，并且不替换 `command`。
- 实测 Codex 0.180 不替换 `.mcp.json` 里的 `${…}`，要写相对路径加 `"cwd": "."`。想同时装进 Claude Code 和 Codex，就像示例那样给 Codex 单独写一份 `.codex-plugin/mcp.json`。
- Myteam 的环境变量不会交给插件。用到其他 `${变量}` 又没有默认值时，会提示缺少哪一个。

**Myteam 不运行**：远程 MCP 服务（http、sse）、钩子、子代理、LSP、输出样式、工作流、消息通道、ChatGPT 应用连接。安装前会列出来。一个插件如果只有这些，会拒绝安装并说明原因。

### 页面

按 MCP Apps 规则，两家通用：工具用 `_meta.ui.resourceUri` 指向 `ui://` 资源，服务在 `resources/read` 里返回 `text/html;profile=mcp-app`。

- 不需要输入、没有标 `destructiveHint` 的工具会成为「更多」里的一个页面，标题取工具的 `title`。**打开页面就会调用这个工具**，结果通过 `ui/notifications/tool-result` 交给页面。
- 页面是一个完整的 HTML，脚本和样式写在里面。支持 `ui/initialize`、`tools/list`、`tools/call`、`resources/read`、`ui/open-link`（每次都会先问你）、`ui/request-display-mode` 和 `ping`。`ui/message`、`ui/update-model-context` 不支持。
- 颜色用标准变量，例如 `--color-background-primary`、`--color-text-primary`。
- 默认不能联网。勾选「联网」后，页面只能访问 `_meta.ui.csp` 里列出的 https、wss 地址。

### 技能

发消息时写 `/插件名:技能名` 加上要求，输入 `/` 会列出来。技能全文随这次任务交给员工，按员工自己的权限执行，不经过插件沙盒。没有点名时不会自动使用。Claude · Cage 里的员工读不到技能附带的文件。

### 权限

两家的清单都没有权限字段，所以由你在安装时勾选，默认全部关闭，之后在「设置…」里改。没有勾选的能力由 macOS 沙盒拦住，插件启动的子进程也一样。

| 权限 | 允许 |
|---|---|
| （无） | 只能读写自己的数据文件夹，以及你在设置里选的文件或文件夹 |
| 文件 | 读写主目录和外接磁盘里的文件。资源库（含 Myteam 数据）和主目录下以点开头的项目始终不可读写 |
| 联网 | 联网 |
| 命令 | 运行命令行程序，受同样的限制 |
| 屏幕、键盘和鼠标 | 连接窗口服务。macOS 还会另外询问屏幕录制和辅助功能权限 |

钥匙串服务、打开其他应用（`open`）和 Apple 事件始终拦截，否则插件可以借它们绕过沙盒。沙盒用来限制越权，**不能保证拦住恶意程序**，只安装信任的插件。

### 数据

| 位置 | 内容 | 卸载后 |
|---|---|---|
| `Myteam/Plugins/Packages/<名称>` | 插件文件 | 删除 |
| `Myteam/Plugins/Data/<名称>` | 插件数据、设置 | 保留 |
| 同上，`grants.json` | 给过的权限 | 删除 |
| macOS 钥匙串 | 敏感设置 | 删除 |

前三项都在 `~/Library/Application Support` 下。团队迁移和备份不包含插件及其数据。

### 还没有的

- 插件的 MCP 工具只供它自己的页面调用，还不能给团队成员使用。
- 没有在线目录，只能从本机文件夹安装。
- 以前 Cage 的 `extension.json` 不再支持。

检查一个插件是否符合官方规则：

```bash
claude plugin validate ./my-plugin
```

代码在 `Sources/MyteamPlugins`（读取、安装、沙盒、进程、页面规则）和 `Sources/MyteamApp/Plugins`（市场、页面）。
