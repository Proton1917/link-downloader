# 链接下载器 macOS 版

本分支面向 Apple Silicon Mac，最低部署目标为 macOS 14。SwiftUI 应用、`linkctl` 命令行和 `link-mcp` 共用当前用户的下载服务。任一入口都能启动服务、查询任务和控制下载。关闭窗口后可从菜单栏回到下载列表，退出应用后服务继续工作。

这是 [MoyerZhang-Claude/link-downloader](https://github.com/MoyerZhang-Claude/link-downloader) 的独立衍生版本，由 [Proton1917 的 macos 分支](https://github.com/Proton1917/link-downloader/tree/macos) 维护。Copyright (C) 2026 MoyerZhang-Claude。项目沿用 [GPL-3.0](../LICENSE) 和[原作者的组件声明](../notices/common.txt)。上游维护 Windows 和 Android，[开发说明](../使用文档/开发说明.md) 欢迎通过 Fork 开发其他平台版本。

## 安装与使用

打开 `LinkDownloader-<版本>-macos-arm64.dmg`，把 `LinkDownloader.app` 拖进 Applications，再启动应用。首次提交下载时，macOS 可能请求访问所选目录。开发者在本地构建时可以直接打开 `dist/LinkDownloader.app`。命令行也可以直接使用应用内的二进制文件。

```sh
export PATH="/Applications/LinkDownloader.app/Contents/MacOS:$PATH"
linkctl ensure
linkctl download https://www.rfc-editor.org/rfc/rfc9110.txt
linkctl list-tasks
linkctl watch
```

在“新建下载”粘贴一条或多条链接，按 ⌘↩ 解析。网盘分享可展开目录、勾选文件或整个文件夹。磁力链接和种子需要点“打开分享”。常见视频站点会自动查询清晰度，其他网址可以在解析结果中切换“直链”和“视频”。“正在下载”提供暂停、继续、重试和取消。“已完成”和侧栏中的“最近下载”可以在 Finder 中定位文件。“下载历史”列出队列保留的记录，按 ⌘F 搜索文件名。取消任务会移除对应记录和下载中的临时文件，已完成的成品继续保留。

在“网盘账号”中用百度、夸克或 123 云盘扫码，PikPak 使用浏览器授权，MEGA 支持匿名分享。网盘的会员、验证码和临时转存规则由各平台决定。Telegram 使用自己的 API 凭据，可通过 `linkctl call tgSetApi -` 从标准输入提供配置，通过 `tgLoginQR` 和 `tgLoginState` 登录。频道浏览和下载保留在引擎接口中。视频入口面向单个点播视频或音频，使用公开可访问的内容。

在“设置”中可选择默认保存位置、外观、完成通知和登录启动。登录启动默认关闭，启用后从下一次登录生效。网盘、BT 和直链由 Go 队列控制连接数、限速和自动重试。视频由独立的 yt-dlp 进程下载，两个队列各自采用设置中的并发上限。

详见 [CLI 和 MCP 工具及 Codex、Claude Code 配置](clients/README.md)。支持资源订阅的 MCP 客户端可订阅 `linkdownloader://tasks`，收到变化通知后读取最新任务快照。

## 从源码构建

构建机需要 Apple Silicon、Xcode 26 或更新版本、Rust 稳定版及 rustfmt、Clippy 和 uv。构建优先使用项目内工具链，Go 的最低版本由 [pan/go.mod](../pan/go.mod) 指定。系统缺少 Go 时脚本会在 `build/toolchain` 中准备 Go 1.27.5。首次构建还会下载 Sparkle 2.11.0、独立的 CPython 3.13.16、视频依赖、Deno 2.9.9 和 FFmpeg 9.1 源码。实际安装的应用自带运行时。

在仓库根目录执行以下命令。

```sh
macos/build.sh
open dist/LinkDownloader.app
macos/dmg.sh
```

构建产物位于 `dist/`，开发时可直接调用 `build/bin/linkctl` 和 `build/bin/link-mcp`。App 的 macOS 版本来自 [Cargo.toml](Cargo.toml) 的 `workspace.package.version`，构建编号位于 [Info.plist](App/Info.plist) 的 `CFBundleVersion`。发布时一并递增，保留上游各端独立的版本号。默认按本机开发用途做临时签名，正式分发需要 Developer ID、Apple 公证和对应的公开源码。

## 后台服务和数据

首次连接时，客户端通过 launchd 在当前图形登录会话启动 `linkd`。服务通过 Unix socket 与各客户端通信，端点仅允许同一用户访问。每行是一条 UTF-8 JSON 消息。请求包含 `id`、`method` 和 `params`。响应带同一个 `id` 和 `result`，错误使用 `code` 和 `error`。订阅端独占一条连接，`subscribe` 返回成功后继续接收事件。慢客户端断开后应重连并重新查询 `listTasks`。

默认数据目录为 `~/Library/Application Support/LinkDownloader`。可为三个入口统一设置 `LINK_DOWNLOADER_HOME` 指向独立的绝对路径。现有目录权限须为 700，完整的 `service.sock` 路径须短于 104 字节。

| 数据 | 所属组件和用途 |
| --- | --- |
| `pan/tasks.json`、`pan/settings.json` | Go 引擎保存任务、断点和下载设置。来源链接可能带访问参数，请按私有数据保管 |
| `pan/accounts.dat`、`pan/telegram.dat` | 引擎用 AES-256-GCM 保存登录信息，服务通过 Keychain 取得加密密钥 |
| `videos.sqlite` | 视频任务和进度，来源网址使用钥匙串中的独立密钥加密 |
| 下载目录中的 `.pandl` 和 `.link-downloader/<任务 ID>` | 断点数据和视频合流前的暂存文件 |
| `service.plist`、`service.log` | 当前会话的 launchd 配置和服务诊断 |

钥匙串中的服务名为 `io.github.Proton1917.LinkDownloader`，账号名为数据目录路径。迁移时需同时保留原密钥和目录对应关系。服务只向引擎子进程传入其密钥。MCP 的账号工具只返回状态信息。

网盘和视频队列分别初始化。单个组件启动失败时，应用显示受影响的组件，其余队列继续工作。排除原因后点击“重试”。`linkctl call taskSnapshot` 同时返回可读取的 `tasks` 和按组件列出的 `issues`。按任务 ID 查询只访问该任务所属的队列。用户目录、钥匙串和本地通信是整个服务的共同依赖。

如果需要停止默认服务，先退出应用及订阅客户端，再执行 `launchctl bootout "gui/$(id -u)/io.github.Proton1917.LinkDownloader.service"`。下次调用客户端会再次启动。登录启动由 `linkctl login enable`、`disable`、`status` 管理。

## 同步上游与回归测试

本地 `main` 跟踪 `upstream/main`，开发分支 `macos` 跟踪 `origin/macos`。在工作区干净时运行 `macos/upstream.sh sync`，脚本抓取上游标签和主分支，检查快进与合并冲突，快进本地 `main`，回到 `macos` 合并并运行整套测试。发布到 Fork 由维护者另行执行。

```sh
macos/upstream.sh check
macos/upstream.sh sync
```

`macos/test.sh` 可以单独运行。它构建 App，检查 Rust、Go 和上游 Python 接口，验证真实引擎进程，制作并只读挂载 DMG，在临时数据目录运行 CLI 与 MCP。测试会中断自己启动的服务和引擎，检查恢复、断点、文件内容、视频合流及退出清理。视频样本取自 W3C 的 Sintel 预告片，可用 `LINK_DOWNLOADER_TEST_VIDEO` 指定同一份本地 MP4。设置 `RUN_WINDOW_TEST=1` 还会运行 SwiftUI 窗口测试，截图保存到 `build/screenshots/`。测试使用当前 macOS 用户的图形登录会话及钥匙串。

[macOS 工作流](../.github/workflows/macos.yml) 面向 `macos` 分支的推送和 PR，上传本次构建的 DMG 作为 CI 产物。Fork 的 Actions 由仓库所有者控制。

Go 适配通过 [overlay](engine/overlay.json) 注册 `addDirect` 和 `getTask`，同时在构建副本中修复续写时进程中断的恢复问题。详见 [源码审计与 IPC 覆盖](engine/README.md)。[视频准备脚本](video/stage.sh) 把上游模块复制到构建目录后应用断网恢复补丁。开发、测试、应用包都使用这份适配。补丁冲突或接口测试失败时，先核对上游定义再更新适配。详见 [视频模块](video/README.md)。

## Sparkle 更新

macOS 更新使用独立的 HTTPS appcast。首次发布时，运行 `macos/scripts/bootstrap.sh`，用 Sparkle 的 `generate_keys` 为本项目建立长期签名密钥，妥善保存钥匙串中的私钥。以下示例假设更新源使用 Fork 的最新正式 Release。

```sh
account=io.github.Proton1917.LinkDownloader.Sparkle
build/Sparkle/bin/generate_keys --account "$account"
export SPARKLE_PUBLIC_KEY=$(build/Sparkle/bin/generate_keys --account "$account" -p)
export SPARKLE_FEED_URL=https://github.com/Proton1917/link-downloader/releases/latest/download/appcast.xml
export CODESIGN_IDENTITY="Developer ID Application: 由维护者填写"
macos/build.sh
macos/dmg.sh
macos/appcast.sh
```

`macos/appcast.sh` 在本地生成 `dist/updates/appcast.xml` 和签名更新 ZIP，默认地址对应 `macos-v<版本>` 标签。使用自有下载服务器时，设置以斜杠结尾的 `SPARKLE_DOWNLOAD_PREFIX`。将经过公证的应用打入安装映像和更新 ZIP，按 GPL-3.0 提供对应版本的完整源代码与构建方法。上传时保持已签名归档的内容和文件名。开发包在更新源和公钥配齐前提供 GitHub 发布页入口。
