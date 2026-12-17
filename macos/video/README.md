# macOS 视频解析和下载

开发环境运行 `bash macos/video/setup.sh`，使用 `build/video-venv/bin/python -IB macos/video/worker.py` 启动。脚本沿用上游 `constraints.txt`，安装与视频相关的 Python 3.13 依赖。FFmpeg 和 ffprobe 装在同一目录，Deno 用于 YouTube 的 JavaScript 验证。开发时可以从 `PATH` 或 Homebrew 找到这些程序。

构建时运行 `bash macos/video/bundle.sh "$Contents"`，将上游 `app`、视频进程、独立 CPython 3.13.16、锁定的 Python 包与许可一起放入应用资源目录。服务使用 `Contents/Resources/video/python/bin/python3 -IB Contents/Resources/video/worker.py` 启动。FFmpeg、ffprobe 和 Deno 可随应用放在 `Contents/Resources/video/bin`。

## 进程接口

每次启动从标准输入读取一行 JSON，执行一次操作。

```json
{"action":"formats","url":"https://interactive-examples.mdn.mozilla.net/media/cc0-videos/flower.mp4"}
```

查询返回 `result`，包含 `title` 和 `formats`。每个选项包含字符串 `id`、`label`、`ext` 和整数 `height`、`size`。高度或字节数为 `0` 表示缺少该项信息。

```json
{"action":"download","url":"https://interactive-examples.mdn.mozilla.net/media/cc0-videos/flower.mp4","format":"mp4","saveDir":"/Users/example/Downloads","id":"example-download"}
```

`format` 接受查询返回的 `id`，省略、留空或填 `best` 时使用 yt-dlp 的默认最高质量选择。`saveDir` 为绝对路径。`id` 允许英文字母、数字、短横线和下划线，长度为 1 到 128 个字符。

下载在标准输出逐行发送 `progress`，包含 `downloaded`、`size`、`speed`、`phase`、`name`。速度以字节每秒表示，`phase` 为 `downloading`、`reconnecting` 或 `merging`。分片下载遇到断网时会等待网络恢复，连续约三分钟没有进展时保留暂存文件供重试。成功时发送 `result`，包含 `filePath`、`name`、`size`，随后以状态码 0 退出。失败时发送 `error` 字符串，随后以非零状态码退出。

服务为 worker 创建独立进程组，设置 `LINK_DOWNLOADER_VIDEO_WATCH_STDIN=1`，并将输入写端保持到进程收尾。服务意外退出时，输入关闭会让 worker 结束自己的进程组。点暂停可向进程组发 `SIGTERM`。恢复同一任务时沿用 `id`、`url`、`format` 和 `saveDir`，程序在保存目录下的 `.link-downloader/<id>` 读取暂存文件。任务结束后，服务可在清理任务时移除对应的暂存目录。同名文件依次使用 ` (1)`、` (2)` 等后缀。

`LINK_DOWNLOADER_VIDEO_DATA` 可指定上游模块使用的数据位置。默认开发时使用 `build/video-data`，应用包使用 `~/Library/Application Support/LinkDownloader`。

## 断网恢复回归

`stage.sh` 将上游 Python 模块复制到独立构建目录，并在副本中应用代理断连识别补丁。开发、打包和回归测试均使用这一实现。

```sh
bash macos/video/stage.sh
PYTHONSAFEPATH=1 PYTHONPATH="$PWD/build/video-core:$PWD/tools:$PWD" \
  build/video-venv/bin/python tools/test_core_offline.py -v \
  FragFixTest.test_header_segment_is_not_repeated FragFixTest.test_lost_network_is_not_missing
```
