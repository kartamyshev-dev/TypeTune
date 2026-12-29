#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build/check
tmp=$(mktemp -d .build/check/punctuation.XXXXXXXX)
trap 'rm -f -- "$tmp/checks" "$tmp/pilot"; rmdir "$tmp"' EXIT
swiftc Sources/Decisions/CodeContext.swift Sources/Decisions/SignEdits.swift Checks/Punctuation/SelfTest.swift -o "$tmp/checks"
"$tmp/checks" >&2
[ "$#" -gt 0 ] || exit 0
swift build -c release --product ModelBench >&2
bin=$(swift build -c release --show-bin-path)
export DYLD_FRAMEWORK_PATH="$PWD/.runtime/build-apple/llama.xcframework/macos-arm64_x86_64"
swiftc -O -I "$bin" -F "$DYLD_FRAMEWORK_PATH" -framework llama "$bin/Decisions.o" "$bin/Inference.o" \
    Checks/Punctuation/main.swift -o "$tmp/pilot"
"$tmp/pilot" "$@"
