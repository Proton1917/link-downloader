root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export PATH="$root/build/toolchain/go/bin:$PATH"
export GOOS=darwin GOARCH=arm64 GOTOOLCHAIN=local
export GOCACHE="$root/build/go-cache" GOPATH="$root/build/gopath"
export GOMODCACHE="$GOPATH/pkg/mod" TMPDIR="$root/build/tmp"
export GOMAXPROCS="${GOMAXPROCS:-5}"
export MACOSX_DEPLOYMENT_TARGET=14.0
# cgo 的编译缓存会跟踪编译器选项，显式指定部署版本以免复用宿主系统的目标文件。
export CGO_CFLAGS="-O2 -g -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
export CGO_LDFLAGS="-mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
tags=nowebtorrent,purego_utp
mkdir -p "$TMPDIR"
