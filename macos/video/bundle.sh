#!/bin/bash
set -euo pipefail

if [[ $# != 1 ]]; then
    printf '%s\n' '用法: bash macos/video/bundle.sh <应用程序的 Contents 路径>' >&2
    exit 2
fi

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
contents=$1
resources="$contents/Resources"
video="$resources/video"
setup="$root/macos/video/setup.sh"

python=$(bash "$setup" --print-standalone-python)
runtime=$(cd -- "$(dirname -- "$python")/.." && pwd)
work=$(mktemp -d "$root/build/video-tmp/bundle.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
bash "$setup" --target "$work/site-packages"

mkdir -p "$video/python" "$video/site-packages" "$video/notices"
rsync -a --delete --exclude=__pycache__ --exclude='*.pyc' "$runtime/" "$video/python/"
rsync -a --delete --exclude=__pycache__ --exclude='*.pyc' --exclude='/bin' \
    "$work/site-packages/" "$video/site-packages/"
bash "$root/macos/video/stage.sh" "$resources"
cp "$root/macos/video/worker.py" "$video/worker.py"
cp "$root/LICENSE" "$root/notices/common.txt" "$video/notices/"
