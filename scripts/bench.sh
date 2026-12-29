#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
swift build --package-path "$root" -c release --product ModelBench >&2
bin=$(swift build --package-path "$root" -c release --show-bin-path)
export DYLD_FRAMEWORK_PATH="$root/.runtime/build-apple/llama.xcframework/macos-arm64_x86_64"
exec "$bin/ModelBench" "$@"
