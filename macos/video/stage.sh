#!/bin/bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
stage=${1:-"$root/build/video-core"}
mkdir -p "$stage"
stage=$(cd -- "$stage" && pwd -P)
if [[ "$stage" == "$root" || -L "$stage/app" ]]; then
    printf '%s\n' '请将视频模块写入独立的构建目录。' >&2
    exit 1
fi
mkdir -p "$stage/app"
rsync -a --delete --exclude=__pycache__ --exclude='*.pyc' "$root/app/" "$stage/app/"
patch -s -f -F 0 -p1 -d "$stage" -i "$root/macos/video/fragfix-proxy.patch"
