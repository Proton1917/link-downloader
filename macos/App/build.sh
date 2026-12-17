#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
output="${1:-$root/build/bin/LinkDownloader}"
frameworks="$root/build/Sparkle"
if [[ ! -d "$frameworks/Sparkle.framework" ]]; then
    echo "构建需要 $frameworks/Sparkle.framework" >&2
    exit 1
fi
mkdir -p "$root/build/app-work" "$(dirname "$output")"
export TMPDIR="$root/build/app-work"
work="$(mktemp -d "$TMPDIR/swift.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 6 -target arm64-apple-macosx14.0 -O -whole-module-optimization \
    -module-cache-path "$work/modules" -module-name LinkDownloader \
    -F "$frameworks" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    "$root"/macos/App/*.swift -o "$work/LinkDownloader"
mv -f "$work/LinkDownloader" "$output"
