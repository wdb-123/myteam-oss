# 随手记

Myteam 的插件示例，同时符合 Claude Code 和 Codex 的插件格式，可以复制后修改。

- `.claude-plugin/plugin.json`、`.codex-plugin/plugin.json`：两家各自的清单。
- `.mcp.json`、`.codex-plugin/mcp.json`：两家各自的 MCP 配置。Codex 不替换 `${CLAUDE_PLUGIN_ROOT}`，所以用相对路径。
- `server.py`：本机 MCP 服务，保存、查找和删除笔记，只用 Python 标准库，不需要任何权限。
- `view/`：MCP Apps 页面。服务把脚本和样式合进一个 HTML，以 `ui://quick-notes/notes` 返回。
- `skills/tidy`：技能，在 Claude Code 和 Myteam 里用 `/quick-notes:tidy` 加上笔记内容调用。

在 Myteam 里打开「更多 → 插件市场 → 从文件夹安装…」，选择这个文件夹。需要先装好 `python3`。
