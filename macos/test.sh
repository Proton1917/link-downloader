#!/bin/bash
set -euo pipefail
. "$(dirname "$0")/scripts/environment.sh"

macos/build.sh
cargo fmt --manifest-path macos/Cargo.toml --all --check
cargo clippy --manifest-path macos/Cargo.toml --workspace --locked --all-targets -- -D warnings
macos/engine/test.sh "$root/dist/LinkDownloader.app/Contents/MacOS/pan-engine"
python="$root/build/video-venv/bin/python"
PYTHONSAFEPATH=1 PYTHONPATH="$root/build/video-core:$root/tools:$root" \
    "$python" tools/release_check.py --bare 两端一致性 核心离线测试 软件更新测试 审计用例 内核接口 "Go vet" "Go 测试"
go build -trimpath -o build/bin/serve-files macos/tests/serve.go
macos/dmg.sh
macos/tests/disk-image.sh
