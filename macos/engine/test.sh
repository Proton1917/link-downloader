#!/bin/bash
set -eu
. "$(dirname "$0")/../scripts/environment.sh"

cd "$root/pan"
if [[ $# == 1 ]]; then
    export PAN_BINARY="$1"
else
    work=$(mktemp -d "$TMPDIR/pan-engine.XXXXXXXX")
    trap 'rm -rf "$work"' EXIT
    export PAN_BINARY="$work/pan-engine"
    "$root/macos/engine/build.sh" "$PAN_BINARY"
    # 单独运行时检查上游关键路径，整套测试由 release_check.py 覆盖。
    go test -mod=readonly -trimpath -tags "$tags" -count=1 -v \
        -run '^Test(Protocol|ExclusiveDirectory|RequireLoginKey|VerifyFunctions|VerifyMD5OrCRC32|FetchSelectedFiles|FetchSingleFilePauseResume|DetectShareTexts|ParseLink|FindLinks)$' \
        ./cmd/pan-engine ./internal/engine ./internal/share ./internal/provider/telegram ./internal/provider/torrent
fi

go test -mod=readonly -trimpath -overlay=../macos/engine/overlay.json -tags "$tags" -count=1 \
    -run '^Test(Audit.*|TwoCrashes|CrashAtStart|PauseResume|ResumeAfterRestart|CheckpointAfterReconnect)$' \
    ./internal/queue

torrent=$(go list -mod=readonly -m -f '{{.Dir}}' github.com/anacrolix/torrent)
export LOCAL_TORRENT="$torrent/testdata/sintel.torrent"
export PAN_PROTOCOL="$root/pan/protocol.json"
go test -mod=readonly -trimpath -count=1 -timeout=90s -v ../macos/engine/ipc_test.go
