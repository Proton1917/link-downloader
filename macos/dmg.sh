#!/bin/bash
set -euo pipefail
. "$(dirname "$0")/scripts/environment.sh"

app="$root/dist/LinkDownloader.app"
codesign --verify --deep --strict "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
name="LinkDownloader-$version-macos-arm64.dmg"
work=$(mktemp -d "$TMPDIR/dmg.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir "$work/disk"
ditto "$app" "$work/disk/LinkDownloader.app"
ln -s /Applications "$work/disk/Applications"
hdiutil create -volname LinkDownloader -format UDZO -fs HFS+ -srcfolder "$work/disk" "$work/$name"
if [[ -n ${CODESIGN_IDENTITY:-} ]]; then
    codesign --timestamp --sign "$CODESIGN_IDENTITY" "$work/$name"
fi
mv "$work/$name" "$root/dist/$name"
printf '磁盘映像已生成 %s\n' "$root/dist/$name"
