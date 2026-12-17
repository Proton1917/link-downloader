#!/bin/bash
set -euo pipefail
. "$(dirname "$0")/scripts/environment.sh"

macos/scripts/bootstrap.sh
mkdir -p build/bin dist
work=$(mktemp -d "$TMPDIR/package.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/LinkDownloader.app"
contents="$app/Contents"
resources="$contents/Resources"
mkdir -p "$contents/MacOS" "$contents/Frameworks" "$resources"

macos/engine/build.sh
export RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=$HOME=~"
cargo build --manifest-path macos/Cargo.toml --locked --workspace --release --target aarch64-apple-darwin
for binary in linkd linkctl link-mcp; do
    cp "$CARGO_TARGET_DIR/aarch64-apple-darwin/release/$binary" "$work/$binary"
    mv -f "$work/$binary" "build/bin/$binary"
done
macos/App/build.sh
cp build/bin/{linkctl,linkd,link-mcp,pan-engine,LinkDownloader} "$contents/MacOS/"
for exe in "$contents"/MacOS/*; do lipo -verify_arch arm64 "$exe"; done
ditto build/Sparkle/Sparkle.framework "$contents/Frameworks/Sparkle.framework"

icons="$work/LinkDownloader.iconset"
mkdir -p "$icons"
for side in 16 32 128 256 512; do
    for scale in 1 2; do
        pixels=$((side * scale))
        suffix=""
        if [[ $scale == 2 ]]; then suffix=@2x; fi
        sips -z "$pixels" "$pixels" 图标设计/星芒落点/图标_1024.png \
            --out "$icons/icon_${side}x${side}${suffix}.png" >/dev/null
    done
done
iconutil -c icns -o "$resources/LinkDownloader.icns" "$icons"
macos/video/bundle.sh "$contents"
macos/scripts/media-tools.sh "$resources/video"
cp build/Sparkle/LICENSE "$resources/video/notices/Sparkle-LICENSE.txt"
build/video-venv/bin/python -IB macos/scripts/package.py "$contents"
macos/scripts/sign.sh "$app"
target="$root/dist/LinkDownloader.app"
if [[ -e "$target" ]]; then
    [[ $(plutil -extract CFBundleIdentifier raw "$target/Contents/Info.plist") == io.github.Proton1917.LinkDownloader ]]
    mv "$target" "$work/previous.app"
fi
mv "$app" "$target"
printf '应用程序已生成 %s\n' "$target"
