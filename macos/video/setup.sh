#!/bin/bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
export UV_CACHE_DIR="$root/build/video-uv-cache"
export TMPDIR="$root/build/video-tmp"
mkdir -p "$TMPDIR"

standalone_python() {
    local release=20261020 version=3.13.16 arch runtime work archive
    case $(uname -m) in
        arm64) arch=aarch64 ;;
        x86_64) arch=x86_64 ;;
        *) printf '%s\n' 'macOS Python 运行时支持 Apple Silicon 和 Intel。' >&2; return 1 ;;
    esac
    runtime="$root/build/video-python-$version-$arch"
    if [[ ! -x "$runtime/bin/python3" ]]; then
        work=$(mktemp -d "$TMPDIR/runtime.XXXXXXXX")
        (
            trap 'rm -rf -- "$work"' EXIT
            archive="$work/runtime.tar.gz"
            curl --fail --silent --show-error --location --max-time 120 --max-filesize 30000000 \
                "https://github.com/astral-sh/python-build-standalone/releases/download/$release/cpython-$version%2B$release-$arch-apple-darwin-install_only.tar.gz" \
                --output "$archive" &&
            tar -xzf "$archive" -C "$work" &&
            "$work/python/bin/python3" -IB -c 'import sys; assert sys.version_info[:3] == (3, 13, 16)' &&
            mv -h "$work/python" "$runtime"
        ) || return
    fi
    printf '%s\n' "$runtime/bin/python3"
}

install_packages() {
    uv pip install "$@" --only-binary :all: --constraint "$root/constraints.txt" 'yt-dlp[default,curl-cffi]' requests
}

case ${1:-} in
    --print-standalone-python)
        standalone_python
        ;;
    --target)
        python=$(standalone_python)
        install_packages --python "$python" --target "$2"
        ;;
    *)
        venv=${1:-"$root/build/video-venv"}
        if [[ ! -x "$venv/bin/python" ]]; then
            python=${VIDEO_BASE_PYTHON:-$(command -v python3.13 || standalone_python)}
            "$python" -IB -c 'import sys; assert sys.version_info[:2] == (3, 13), "需要 Python 3.13"'
            uv venv --python "$python" "$venv"
        fi
        "$venv/bin/python" -IB -c 'import sys; assert sys.version_info[:2] == (3, 13), "虚拟环境需要 Python 3.13"'
        install_packages --python "$venv/bin/python"
        bash "$root/macos/video/stage.sh"
        "$venv/bin/python" -IB -c 'import yt_dlp.version; print("yt-dlp", yt_dlp.version.__version__)'
        ;;
esac
