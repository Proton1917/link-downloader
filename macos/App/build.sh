#!/bin/bash
set -euo pipefail

. "$(dirname "$0")/../scripts/environment.sh"
output="${1:-$root/build/bin/LinkDownloader}"
[[ "$output" == /* ]] || output="$invocation_dir/$output"
frameworks="$root/build/Sparkle"
if [[ ! -d "$frameworks/Sparkle.framework" ]]; then
    echo "构建需要 $frameworks/Sparkle.framework" >&2
    exit 1
fi
mkdir -p "$(dirname "$output")"
work="$(mktemp -d "$TMPDIR/swift.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 6 -target "$swift_target" -O -whole-module-optimization \
    -module-cache-path "$work/modules" -module-name LinkDownloader \
    -F "$frameworks" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    "$root"/macos/App/*.swift -o "$work/LinkDownloader"
mv -f "$work/LinkDownloader" "$output"
