#!/bin/bash
set -euo pipefail

. "$(dirname "$0")/environment.sh"
version=9.1
deno=2.9.9
sources="$root/build/media"
ff="$sources/ffmpeg-$version"
js="$sources/deno-$deno"
mkdir -p "$sources"
cd "$sources"

if [[ ! -f "$ff/configure" ]]; then
    curl -fsSL --max-time 180 --max-filesize 16000000 \
        "https://ffmpeg.org/releases/ffmpeg-$version.tar.xz" -o ffmpeg.tar.xz
    tar -xJf ffmpeg.tar.xz
    rm ffmpeg.tar.xz
fi
if [[ ! -x "$ff/ffmpeg" || ! -x "$ff/ffprobe" ]] || ! grep -Fq -- "$min_flag'" "$ff/ffbuild/config.mak"; then
    (
        cd "$ff"
        if [[ -f ffbuild/config.mak ]]; then
            make distclean
        fi
        ./configure --arch=arm64 --target-os=darwin --cc=clang --disable-autodetect \
            --enable-static --disable-shared --disable-debug --disable-doc --disable-ffplay \
            --enable-securetransport --enable-zlib --enable-bzlib --enable-iconv \
            --enable-audiotoolbox --enable-videotoolbox --extra-libs=-liconv \
            --extra-cflags="$min_flag" --extra-ldflags="$min_flag"
        make -j"${MACOS_BUILD_JOBS:-6}" ffmpeg ffprobe
    )
fi
if [[ ! -x "$js/deno" || ! -s "$js/LICENSE.md" ]]; then
    mkdir -p "$js"
    curl -fsSL --max-time 180 --max-filesize 50000000 \
        "https://github.com/denoland/deno/releases/download/v$deno/deno-aarch64-apple-darwin.zip" -o deno.zip
    unzip -oq deno.zip -d "$js"
    rm deno.zip
    curl -fsSL --max-time 30 "https://raw.githubusercontent.com/denoland/deno/v$deno/LICENSE.md" -o "$js/LICENSE.md"
fi
"$ff/ffmpeg" -version | grep -F "ffmpeg version $version "
"$ff/ffprobe" -version | grep -F "ffprobe version $version "
"$js/deno" --version | grep -F "deno $deno "

if [[ $# == 1 ]]; then
    mkdir -p "$1/bin" "$1/notices/FFmpeg"
    cp "$ff/ffmpeg" "$ff/ffprobe" "$js/deno" "$1/bin/"
    cp "$js/LICENSE.md" "$1/notices/Deno-LICENSE.md"
    cp "$ff/LICENSE.md" "$ff/COPYING.LGPLv2.1" "$ff/COPYING.LGPLv3" "$1/notices/FFmpeg/"
fi
