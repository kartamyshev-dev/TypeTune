#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product ModelBench >&2
bin=$(swift build -c release --show-bin-path)
export DYLD_FRAMEWORK_PATH="$PWD/.runtime/build-apple/llama.xcframework/macos-arm64_x86_64"
swiftc -O -I "$bin" -F "$DYLD_FRAMEWORK_PATH" -framework llama "$bin/Decisions.o" "$bin/Inference.o" \
    Checks/Spelling/main.swift -o .build/TypeTuneSpellingChecks
exec .build/TypeTuneSpellingChecks "$@"
