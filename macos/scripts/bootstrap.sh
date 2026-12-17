#!/bin/bash
set -euo pipefail
. "$(dirname "$0")/environment.sh"

[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || {
    echo "请在 Apple Silicon Mac 上原生构建" >&2
    exit 1
}
for tool in cargo rustc xcrun uv rsync; do
    command -v "$tool" >/dev/null || { echo "请安装 $tool" >&2; exit 1; }
done
if ! command -v go >/dev/null; then
    mkdir -p build/toolchain
    curl -fsSL --max-time 180 --max-filesize 80000000 \
        https://go.dev/dl/go1.27.5.darwin-arm64.tar.gz -o build/toolchain/go.tar.gz
    tar -xzf build/toolchain/go.tar.gz -C build/toolchain
    rm build/toolchain/go.tar.gz
fi
go version
if [[ ! -d build/Sparkle/Sparkle.framework ]]; then
    mkdir -p build/Sparkle
    curl -fsSL --max-time 180 --max-filesize 20000000 \
        https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-2.11.0.tar.xz \
        -o build/Sparkle.tar.xz
    tar -xJf build/Sparkle.tar.xz -C build/Sparkle
    rm build/Sparkle.tar.xz
fi
codesign --verify --deep --strict build/Sparkle/Sparkle.framework
macos/video/setup.sh
macos/scripts/media-tools.sh
