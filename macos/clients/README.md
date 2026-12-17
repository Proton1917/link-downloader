# Link Downloader 命令行与 MCP

`linkctl` 和 `link-mcp` 与 macOS 应用共用下载服务、任务队列和账号状态。首次实际调用会自动启动服务。标准安装的程序位于 `/Applications/LinkDownloader.app/Contents/MacOS/`，从源码构建的程序位于仓库的 `build/bin/`。

## 命令行

```sh
export PATH="/Applications/LinkDownloader.app/Contents/MacOS:$PATH"

linkctl ensure
linkctl download https://www.rfc-editor.org/rfc/rfc9110.txt
linkctl download https://www.rfc-editor.org/rfc/rfc9110.txt https://www.rfc-editor.org/rfc/rfc9111.txt --save-dir "$PWD"
linkctl list-tasks
```

下载命令返回 `{ "added": [...], "errors": [...] }`。`added[].id` 是下载任务 ID，`errors` 记录入队失败的条目。用 `linkctl task "$TASK_ID"` 查询进度，或用 `linkctl pause`、`resume`、`retry`、`cancel` 管理指定任务。

```sh
# SHARE_TEXT 保存要处理的分享文字。命令读取第一条识别出的分享链接。
share_link=$(linkctl detect "$SHARE_TEXT" | jq -c '.shares[0]')
session_id=$(linkctl open-share "$share_link" | jq -r '.sessionId')
linkctl list-dir "$session_id"
linkctl list-tree "$session_id"
files=$(linkctl filter-files "$session_id" --extension pdf --min-size 1024)
linkctl download-share "$session_id" "$files"
linkctl close-share "$session_id"
```

`open-share` 支持 `--pwd` 指定分享提取码。`list-dir`、`list-tree` 和 `filter-files` 可接收目录 ID。`video-formats URL` 返回格式列表，`download-video URL --format FORMAT_ID` 提交指定格式的视频任务。省略 `--save-dir` 时继承应用的默认下载目录。

普通命令把 JSON 写到标准输出。调用失败时返回非零退出码，并把 JSON 错误写到标准错误。`linkctl watch` 持续输出一行一个 JSON 对象的服务事件，按 Ctrl+C 退出。`linkctl login enable|disable|status` 管理当前 macOS 用户登录后的服务启动设置。`linkctl accounts` 查看网盘账号状态。

`linkctl call METHOD [JSON]` 可直接调用后端方法。参数填 `-` 时从标准输入读取 JSON 对象。含账号令牌或密码的参数应通过标准输入传入，减少它们进入命令历史和进程参数的机会。

```sh
linkctl call getSettings
linkctl call task - < task-request.json
```

## MCP

`link-mcp` 使用 MCP 的 stdio 传输。可在 Codex 中执行以下命令添加服务。

```sh
codex mcp add link-downloader -- /Applications/LinkDownloader.app/Contents/MacOS/link-mcp
codex mcp get link-downloader
```

对应的 `~/.codex/config.toml` 配置如下。

```toml
[mcp_servers.link-downloader]
command = "/Applications/LinkDownloader.app/Contents/MacOS/link-mcp"
```

在 Claude Code 中，可把服务添加到当前工作目录的本地配置。

```sh
claude mcp add --scope local --transport stdio link-downloader -- /Applications/LinkDownloader.app/Contents/MacOS/link-mcp
claude mcp get link-downloader
```

团队共用的项目也可在 `.mcp.json` 中配置它。

```json
{
  "mcpServers": {
    "link-downloader": {
      "type": "stdio",
      "command": "/Applications/LinkDownloader.app/Contents/MacOS/link-mcp"
    }
  }
}
```

源码构建时，将上述路径换为 `build/bin/link-mcp` 的绝对路径。也可在配置里加入 `LINK_DOWNLOADER_HOME`，让 MCP 连接指定绝对路径下的独立服务数据目录。

| 操作 | MCP 工具 |
| --- | --- |
| 识别链接、解析分享 | `detect`、`open_share` |
| 遍历、筛选并释放会话 | `list_dir`、`list_tree`、`filter_files`、`close_share` |
| 提交直链、批量直链和选定分享文件 | `download`、`download_batch`、`download_share` |
| 查看视频格式并提交下载 | `video_formats`、`download_video` |
| 查询和管理任务 | `list_tasks`、`task`、`pause`、`resume`、`retry`、`cancel` |
| 查询账号状态 | `accounts`、`telegram_status` |

分享下载接收目录遍历或筛选返回的文件条目。要下载整个目录时，先用 `filter_files` 枚举文件，再把返回的文件条目交给 `download_share`。下载工具提交任务后返回 `added` 和 `errors`。使用 `added[].id` 查询后续进度。MCP 对象结果保留后端字段，数组和值放在 `structuredContent.result` 中。

网盘登录和授权在 Link Downloader 界面完成。Telegram 配置和登录使用 `linkctl call` 调用 `tgSetApi`、`tgLoginQR`、`tgLoginState` 等接口，涉及 API 密钥、验证码和密码的 JSON 参数通过标准输入传入。MCP 账号工具仅返回状态字段，下载错误返回稳定的错误代码或入队失败条数。命令行可查看本机后端返回的详细错误。

### 实时任务资源

`resources/list` 列出 `linkdownloader://tasks`。用 `resources/read` 读取它，返回的是 `application/json` 格式的任务数组，与 `list_tasks` 工具使用同一份下载队列数据。

支持 MCP 资源订阅的客户端可用 `resources/subscribe` 订阅该 URI。任务增删、状态变动或进度更新时，客户端收到 `notifications/resources/updated`，再用 `resources/read` 取最新快照。后台服务断开并重新连通后也会发送一次更新通知。用 `resources/unsubscribe` 结束订阅，关闭 MCP 会话时也会释放订阅。此接口使用 MCP `2025-11-25` 及更早版本的资源订阅协议。

部分队列异常时，`linkctl list-tasks` 在标准输出保留可用任务数组，在标准错误输出 JSON `issues`。MCP 的 `list_tasks` 在 `structuredContent.unavailable` 列出受影响的组件，任务资源在 `_meta.unavailable` 中提供相同信息。`pan` 指网盘、直链、BT 和 Telegram，`video` 指 yt-dlp 队列。
