#!/bin/bash
set -euo pipefail
. "$(dirname "$0")/../scripts/environment.sh"

version=$(plutil -extract CFBundleShortVersionString raw dist/LinkDownloader.app/Contents/Info.plist)
volume=$(mktemp -d "$TMPDIR/image.XXXXXXXX")
trap 'rmdir "$volume"' EXIT
hdiutil attach -nobrowse -readonly -mountpoint "$volume" "dist/LinkDownloader-$version-macos-arm64.dmg"
trap 'hdiutil detach "$volume" && rmdir "$volume"' EXIT
app="$volume/LinkDownloader.app"
[[ $(readlink "$volume/Applications") == /Applications ]]
codesign --verify --deep --strict "$app"
[[ $(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist") == "$version" ]]
build/video-venv/bin/python -IBu macos/tests/integration.py "$app"
