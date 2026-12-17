#!/bin/bash
set -euo pipefail
. "$(dirname "$0")/scripts/environment.sh"

app=${1:-"$root/dist/LinkDownloader.app"}
plist="$app/Contents/Info.plist"
codesign --verify --deep --strict "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
build=$(plutil -extract CFBundleVersion raw "$plist")
feed=$(plutil -extract SUFeedURL raw "$plist")
public=$(plutil -extract SUPublicEDKey raw "$plist")
[[ "$feed" == https://* && -n "$public" ]]
prefix=${SPARKLE_DOWNLOAD_PREFIX:-"https://github.com/Proton1917/link-downloader/releases/download/macos-v$version/"}
[[ "$prefix" == https://*/ ]] || { echo "更新包地址前缀需要 HTTPS 和结尾的斜杠" >&2; exit 1; }
if [[ -n ${SPARKLE_PRIVATE_KEY_FILE:-} ]]; then
    signing=(--ed-key-file "$SPARKLE_PRIVATE_KEY_FILE")
else
    signing=(--account io.github.Proton1917.LinkDownloader.Sparkle)
    [[ $(build/Sparkle/bin/generate_keys "${signing[@]}" -p) == "$public" ]] || {
        echo "请核对钥匙串中的 Sparkle 密钥和应用公钥" >&2
        exit 1
    }
fi
work=$(mktemp -d "$TMPDIR/appcast.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
archive="LinkDownloader-$version-macos-arm64.zip"
mkdir -p "$work/archives" "$work/home/Library/Caches"
ditto -c -k --keepParent "$app" "$work/archives/$archive"
CFFIXED_USER_HOME="$work/home" build/Sparkle/bin/generate_appcast "${signing[@]}" \
    --download-url-prefix "$prefix" --maximum-deltas 0 --versions "$build" "$work/archives"
out="$(dirname "$app")/updates"
mkdir -p "$out"
mv "$work/archives/$archive" "$work/archives/appcast.xml" "$out/"
printf '已生成本地更新包和签名信息 %s\n' "$out"
