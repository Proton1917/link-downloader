root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
invocation_dir=$PWD
cd "$root"
export TMPDIR="$root/build/tmp" PYTHONDONTWRITEBYTECODE=1
mkdir -p "$TMPDIR"
MACOSX_DEPLOYMENT_TARGET=$(plutil -extract LSMinimumSystemVersion raw macos/App/Info.plist)
export MACOSX_DEPLOYMENT_TARGET
swift_target=arm64-apple-macosx$MACOSX_DEPLOYMENT_TARGET
min_flag="-mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
export PATH="$root/build/toolchain/go/bin:$PATH"
export GOOS=darwin GOARCH=arm64 GOTOOLCHAIN=local GOMAXPROCS="${GOMAXPROCS:-5}"
export GOCACHE="$root/build/go-cache" GOPATH="$root/build/gopath"
export GOMODCACHE="$GOPATH/pkg/mod"
# cgo 通过编译选项区分各系统版本的缓存。
export CGO_CFLAGS="-O2 -g $min_flag" CGO_LDFLAGS="$min_flag"
tags=nowebtorrent,purego_utp
export CARGO_TARGET_DIR="$root/build/target"
export CARGO_BUILD_JOBS="${MACOS_BUILD_JOBS:-5}"
