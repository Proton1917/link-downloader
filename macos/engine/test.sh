#!/bin/bash
set -eu
. "$(dirname "$0")/env.sh"

work=$(mktemp -d "$TMPDIR/pan-engine.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
export PAN_BINARY="$work/pan-engine"
"$root/macos/engine/build.sh" "$PAN_BINARY"
cd "$root/pan"

go test -mod=readonly -trimpath -overlay=../macos/engine/overlay.json -tags "$tags" -count=1 \
    -run '^Test(Audit.*|TwoCrashes|CrashAtStart|PauseResume|ResumeAfterRestart|CheckpointAfterReconnect)$' \
    ./internal/queue

# 上游 TestProtocol 检查原始注册表，扩展方法由二进制测试覆盖。
go test -mod=readonly -trimpath -tags "$tags" -count=1 -v \
    -run '^Test(Protocol|ExclusiveDirectory|RequireLoginKey|VerifyFunctions|VerifyMD5OrCRC32|FetchSelectedFiles|FetchSingleFilePauseResume|DetectShareTexts|ParseLink|FindLinks)$' \
    ./cmd/pan-engine ./internal/engine ./internal/share ./internal/provider/telegram ./internal/provider/torrent

torrent=$(go list -mod=readonly -m -f '{{.Dir}}' github.com/anacrolix/torrent)
export LOCAL_TORRENT="$torrent/testdata/sintel.torrent"
export PAN_PROTOCOL="$root/pan/protocol.json"
go test -mod=readonly -trimpath -count=1 -timeout=90s -v ../macos/engine/ipc_test.go
