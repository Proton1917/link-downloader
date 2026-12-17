#!/bin/bash
set -eu
. "$(dirname "$0")/../scripts/environment.sh"

output=${1:-"$root/build/bin/pan-engine"}
[[ "$output" == /* ]] || output="$invocation_dir/$output"
mkdir -p "$(dirname "$output")" "$root/build/engine-src"
cd "$root/pan"
stage=$(mktemp -d "$TMPDIR/queue.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
cp internal/queue/{manager,types}.go "$stage/"
patch -s -f -F 0 -p1 -d "$stage" -i "$root/macos/engine/recovery.patch"
mv "$stage/manager.go" "$stage/types.go" "$root/build/engine-src/"
go build -mod=readonly -overlay=../macos/engine/overlay.json -tags "$tags" \
    -trimpath -ldflags="-s -w" -o "$output" ./cmd/pan-engine
