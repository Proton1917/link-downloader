root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
. "$root/macos/engine/env.sh"
export CARGO_TARGET_DIR="$root/build/target"
export CARGO_BUILD_JOBS="${MACOS_BUILD_JOBS:-5}"
export PYTHONDONTWRITEBYTECODE=1
cd "$root"
