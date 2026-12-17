#!/bin/bash
set -euo pipefail
. "$(dirname "$0")/../scripts/environment.sh"

[[ -n ${LINK_DOWNLOADER_HOME:-} && "$LINK_DOWNLOADER_HOME" == "$root/build/"* ]]
work=$(mktemp -d "$TMPDIR/window.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
target="$work/WindowFlow.app/Contents"
contents=${3:-"$root/dist/LinkDownloader.app/Contents"}
mkdir -p "$target/MacOS" "$root/build/screenshots"
cp "$contents/Info.plist" "$target/"
ln -s "$contents/Resources" "$target/Resources"
plutil -replace CFBundleIdentifier -string io.github.Proton1917.LinkDownloader.WindowFlow "$target/Info.plist"
plutil -replace CFBundleExecutable -string WindowFlow "$target/Info.plist"
ln -s "$contents/MacOS/linkctl" "$target/MacOS/linkctl"
options=(-swift-version 6 -parse-as-library -target arm64-apple-macosx14.0
    -module-cache-path "$work/modules" -F "$root/build/Sparkle" -framework Sparkle
    -Xlinker -rpath -Xlinker "$root/build/Sparkle")
xcrun swiftc "${options[@]}" -module-name DownloaderUI -enable-testing \
    -emit-module -emit-module-path "$work/DownloaderUI.swiftmodule" -emit-library \
    macos/App/*.swift -o "$work/libDownloaderUI.dylib"
xcrun swiftc "${options[@]}" -I "$work" -L "$work" -lDownloaderUI \
    macos/tests/AppFlow.swift -o "$target/MacOS/WindowFlow"
export FLOW_SCREENSHOTS="$root/build/screenshots" FLOW_BASE="$1" FLOW_TORRENT="$2"
"$target/MacOS/WindowFlow"
