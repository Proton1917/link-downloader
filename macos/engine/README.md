# macOS 下载引擎与 JSON IPC

`pan-engine` 在 Apple Silicon 上复用 [pan](../../pan/) 的分享解析、账号、下载队列、断点和校验逻辑。macOS 构建通过 [Go overlay](overlay.json) 将 [直链接口](direct_darwin.go) 加入 `cmd/pan-engine` 的方法表。原版同一请求返回“未知的方法”，扩展版将网址和保存目录交给 [Core.AddDirect](../../pan/internal/core/core.go)。

## 构建与启动

从仓库根目录执行以下命令。脚本也接受绝对路径调用。

```sh
macos/engine/build.sh
macos/engine/test.sh
```

构建优先使用 `build/toolchain/go/bin`，其次使用 `PATH` 中的 Go。模块要求 Go 1.27.0 起，本机实测 Go 1.27.5、`darwin/arm64`，标签为 `nowebtorrent,purego_utp`。原版和扩展版均生成 Mach-O arm64 文件。默认输出为 `build/bin/pan-engine`。给 `build.sh` 传入第一个参数可指定产物位置，相对路径以调用目录为准。测试在 `build/tmp` 下构建独立引擎并清理测试数据。

服务通过子进程环境变量 `PAN_ENGINE_KEY` 传入 32 字节随机密钥的 64 位十六进制表示。同一数据目录重开时复用原密钥。进程启动参数为 `-data <独占数据目录> -download <默认下载目录>`，可用 `-app-version` 指定 Telegram 设备显示的版本。Darwin 通过 `flock` 独占 `engine.lock`，账号和 Telegram 会话分别以 AES-256-GCM 写入 `accounts.dat` 和 `telegram.dat`。队列和设置以 JSON 写入 `tasks.json` 和 `settings.json`，其中任务来源可能含带签名的网址，数据目录应限制为当前用户访问。

标准输入和输出每行一个 UTF-8 JSON 对象，日志走标准错误。收到 `ready` 后发送请求，例如 `{"id":1,"method":"listTasks","params":{}}`。请求编号为正整数，回复可乱序，按 `id` 配对。普通请求使用 `id:0` 表示单向通知。`shutdown` 由主循环单独处理。成功读取 `result`，失败读取 `code` 和 `error`，此时 `result` 为 `null`。关闭标准输入同样触发保存和退出。

## 方法与实测范围

[上游协议](../../pan/protocol.json) 列出 52 个方法的请求及响应样例。[注册表](../../pan/cmd/pan-engine/main.go) 定义实际参数和执行方式。[进程测试](ipc_test.go) 按方法名核对覆盖，36 个方法收到正常响应，16 个方法验证了预期的错误回复。正常响应也可能报告登录已结束、二维码过期或任务已入队等中间状态。表内“错误”指本次安全输入触发的业务错误，其余行记录正常回复或实际状态变化。

| 方法 | 输入与结果 | 本机检查 |
| --- | --- | --- |
| `ping`、`debugStacks` | 引擎版本、goroutine 调用信息 | 版本与启动事件一致，读到运行信息 |
| `cancel` | `request` 为原请求编号 | 取消已建立本地 TCP 连接的 `openShare`，原请求返回 `cancelled`，重复取消成功 |
| `shutdown` | 保存进度并退出，返回 `true` | 重开后核对任务和设置 |
| `getSettings`、`saveSettings` | 读取设置、写入完整的 `settings` 对象 | 连接数、限速和重开后的设置一致 |
| `detect`、`openShare` | 输入 `text`，将识别结果中的 `link` 及可选 `pwd` 传给解析器 | 识别本地种子，取得会话和根目录 |
| `listDir`、`listTree` | `sessionId` 加 `dirId` 或文件夹 `ids` | 根目录和目录树内容一致 |
| `downloadNote`、`stageNote` | 按会话查询下载条件，后者接受文件 `sizes` 和目录数 `folders` | 本地种子返回空提示 |
| `addShareTasks`、`closeShare` | 用 `sessionId`、所选 `entries`、`saveDir` 入队，关闭时传会话编号 | 勾选种子文件入队，关闭后再列目录返回 `session_expired` |
| `accounts`、`logout` | 读取五个平台的状态，按 `provider` 清除本地登录 | 空目录返回五项，夸克空账号的退出请求成功 |
| `startQR` | 按 `provider` 开始登录 | 错误，MEGA 使用匿名分享 |
| `pollQR` | `provider`、`qrId` | 夸克返回 `expired` |
| `loginToken`、`refreshAccount` | 向指定平台提交 `token` 或用可选的 `force` 刷新状态 | 错误，空凭据和空账号分别被拒绝 |
| `listTasks`、`pause`、`resume` | 列出任务，按 `id` 暂停或继续 | 已暂停、运行中、已完成的状态与文件相符 |
| `pauseMany`、`resumeMany`、`pauseAll`、`resumeAll` | 对 `ids` 或整个队列操作 | 逐次等待真实状态变化 |
| `retryFailed`、`removeMany` | 重试并返回计数，按 `ids` 和 `deleteFile` 移除 | 普通文件作为保存目录时触发 `file`，重试一项后移除该任务 |
| `clearCompleted` | 移除已完成的记录 | 清空后仍可读取下载文件 |
| `pendingCaptchas` | 读取待处理的验证码 | 空列表 |
| `submitCaptcha`、`cancelCaptcha`、`refreshCaptcha` | 按 `id` 操作，提交还需 `code` | 错误，空答案和已失效的请求被拒绝 |
| `tgStatus`、`tgConfig`、`tgSetApi` | 读取状态、配置 `proxy`、设置 `apiId` 和 `apiHash` | 空代理、恢复默认凭据，检查公开构建的初始状态 |
| `tgDetect` | 识别 `text` 中的链接 | 识别 `tg://saved` 收藏夹 |
| `tgLoginQR`、`tgSendCode` | 扫码登录或按 `phone` 请求验证码 | 错误，缺少 API 凭据时返回 `api_required`，空手机号在本地被拒绝 |
| `tgLoginState`、`tgCancelLogin`、`tgLogout` | 查询登录阶段、取消登录、退出账号 | 取消后返回 `stage: error`，空账号退出成功 |
| `tgResendCode`、`tgSignIn`、`tgPassword` | 在登录会话内重发、提交 `code` 或 `password` | 错误，登录会话已关闭 |
| `tgDialogs`、`tgOpen` | 列出对话，按 `url` 打开频道或收藏夹 | 错误，返回 `login_required` |
| `tgClose` | 关闭 `sessionId` | 清理空会话成功 |
| `tgScan`、`tgThumbs`、`tgDownload` | 以 `sessionId` 为索引，按 `kind`、`limit` 扫描，按消息 `ids` 获取缩略图或下载到 `saveDir` | 错误，返回 `session_expired` |
| `addDirect`（macOS 扩展） | `ids` 是 HTTP(S) 网址数组，`saveDir` 为空时采用默认目录。分别读取 `added` 和 `errors` | 一条有效直链与一个本地文件 URI 混合提交，一项入队，一项返回错误 |
| `getTask`（macOS 扩展） | 按 `id` 调用 Go 队列的 `Get`，任务移除后返回 `null` | 完成时与队列视图一致，移除后返回空值 |

## 事件和传输

[TestProtocol](../../pan/cmd/pan-engine/protocol_test.go) 在上游注册表上按 Go 类型严格解码全部八类事件。扩展版进程实际发出五类。

| 事件 | 消费方式 | 验证方式 |
| --- | --- | --- |
| `ready` | 读取 `version`、`settings`、`loginWarning` | 启动和重开 |
| `fatal` | `data` 是启动错误，进程退出码为 2 | 缺少密钥 |
| `tasks` | 按 `updated` 和 `removed` 合并任务变化 | 添加、更新和移除任务 |
| `progress` | 读取 `items`、`running`、`totalSpeed` | 根据已传输字节数触发暂停 |
| `addProgress` | 按 `sessionId` 更新 `folders` 和 `files` | 读取种子目录树和添加分享任务 |
| `listProgress` | 按 `sessionId`、`dirId` 更新分页进度，首批可带 `entries` | 协议结构检查 |
| `tgScanProgress` | 按 `sessionId`、`kind` 更新 `loaded`、`total` | 协议结构检查 |
| `captcha` | 收到通知后调用 `pendingCaptchas` | 协议结构检查 |

直链测试用本机 HTTP 服务提供构建所得的引擎文件。暂停后退出，重开引擎读取同一数据目录，核对 Range 请求起点和已保存偏移，并逐字节比较最终文件与源文件。远端只提供整文件时，引擎采用单连接从头下载。

[队列补丁](recovery.patch) 只写入 `build/engine-src`。引擎核实已暂停的单文件断点后，在开始续写前持久化 `writing`。正常交还文件时更新文件记录并清除该状态。进程在两次检查点之间异常退出时，最近写入会使修改时间晚于记录。[恢复判断](recovery_darwin.go) 只对首次中断的续写任务接受这种时间差，要求来源支持 Range、设备号与 inode 相符、分段状态与实际文件长度一致，并且最后修改时间早于本次引擎启动。普通暂停和替换文件继续走上游的严格检查。恢复从已保存的分段继续，之后的进度可由引擎重写。

BT 的 IPC 测试读取依赖库中真实的 `sintel.torrent`，故意选择普通文件作为目标目录，让队列在进入传输前返回文件错误。另用上游的 `TestFetchSelectedFiles` 和 `TestFetchSingleFilePauseResume` 在 `127.0.0.1` 执行两端传输，关闭 DHT 和 Tracker，验证勾选文件、分块校验与续传。网盘登录、远端转存、在线验证码、Telegram 在线会话及公网 BT 传输均在本次实测范围之外。

## Go 源码审计

`pan/` 共 20 个 Go 包、160 个 Go 文件。按 `go list` 的构建选择，Darwin 默认标签下有 81 个实现文件和 73 个测试文件，另有 4 个 Windows 实现和 2 个 `realnet` 测试。Darwin 的 `go vet -tags nowebtorrent,purego_utp,realnet ./...` 通过。Windows 专用文件由 `windows/amd64` 交叉静态检查覆盖。测试脚本选择协议、文件锁、密钥、分享及 Telegram 识别、校验和本地 BT 用例。静态检查范围和实际运行范围分列如下。

| 目录（相对 `pan/`） | 文件数（含测试） | 平台与调用关系 |
| --- | ---: | --- |
| `cmd/pan-engine` | 11 | 入口、文件锁、密钥检查、IPC 调度和事件合并。Darwin 采用 `lock_other.go` |
| `cmd/pandl-check`、`cmd/pandl-cli`、`cmd/speedtest` | 1、6、1 | 独立诊断、命令行与测速入口。应用构建只选择 `cmd/pan-engine` |
| `internal/account`、`internal/config` | 7、1 | Darwin 使用 `protect_other.go`，密钥由外壳提供。配置层规范化连接数、代理和目录 |
| `internal/core` | 11 | 注册各平台，管理分享会话、目录展开、验证码和队列。含一项公网测试 |
| `internal/engine` | 24 | HTTP 探测、分段、重连、限速和校验。Darwin 使用 `sparse_other.go`，由文件系统处理稀疏分配 |
| `internal/fsutil`、`internal/problem` | 5、1 | 文件名清理、重名分配和原子写入。请求与任务共用错误码 |
| `internal/queue` | 24 | 任务状态、临时文件、断点、清理记录与重开。Darwin 的 `files_unix.go` 以设备号和 inode 识别文件 |
| `internal/share` | 6 | 分享、提取码、磁力、种子和直链识别，以及分页与转存提示 |
| `internal/provider/direct` | 2 | 解析 HTTP(S) 直链并探测 Range。平台校验方法留空 |
| `internal/provider/baidu`、`quark`、`pan123` | 9、9、9 | 复用分享、账号及临时转存记录。依据来源提供的信息，百度使用 MD5 或 CRC32，夸克使用 CRC64，123 云盘使用 MD5 |
| `internal/provider/mega`、`pikpak` | 4、8 | MEGA 按偏移解密并校验 MAC。PikPak 支持凭据续期、转存和 GCID 校验 |
| `internal/provider/telegram` | 14 | Darwin 设备名为 Mac，系统名为 macOS。通过 `Source.Open` 按偏移读取 MTProto 数据 |
| `internal/provider/torrent` | 7 | 种子缓存、文件选择与 `Source.Fetch` 分块下载。含一项公网测试 |

队列将下载内容写入 `.pandl` 临时文件，把断点记录在 `tasks.json`。平台提供 `Source.Verify` 时先校验再改名。调用方读取任务的 `verified` 字段展示实际校验方式。上游 `TestVerifyFunctions` 和 `TestVerifyMD5OrCRC32` 已验证 MD5、CRC32、CRC64 及备选校验逻辑。各网盘使用何种校验的结论来自适配器源码。
