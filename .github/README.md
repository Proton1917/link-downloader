# 链接下载器 · macOS

这是 [MoyerZhang-Claude/link-downloader](https://github.com/MoyerZhang-Claude/link-downloader) 的 Apple Silicon 衍生版本。原生 macOS 应用、CLI 和 MCP Server 共用一个后台下载服务。关闭窗口后任务继续运行，也可以从另一个客户端查询、暂停或恢复。

在 macOS 14 及以上版本使用。构建机需要 Xcode 26 或更新版本、Rust、uv 和 Go 1.27。构建脚本可以在项目内准备 Go。以下命令从仓库根目录运行。

```sh
macos/build.sh
open dist/LinkDownloader.app
```

[安装、使用与更新](../macos/README.md) · [命令行、Codex 和 Claude Code](../macos/clients/README.md) · [引擎与 IPC](../macos/engine/README.md) · [视频解析](../macos/video/README.md)

上游的 Windows 和 Android 版本见[原项目说明](../README.md)。Copyright (C) 2026 MoyerZhang-Claude。衍生版本遵循 [GPL-3.0](../LICENSE)。
