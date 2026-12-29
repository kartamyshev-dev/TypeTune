#!/bin/sh
# The whole-phrase correction on 130 open phrases, word by word as the app does it: scripts/check-phrases.sh <gemma-4-E2B-it-Q4_K_M.gguf> [-v]
set -eu
model=${1:?Укажите файл модели Gemma 4 E2B}
model=$(cd "$(dirname "$model")" && pwd)/$(basename "$model")
cd "$(dirname "$0")/.."
swift build -c release --product WorkbenchChecks >&2
bin=$(swift build -c release --show-bin-path)
export DYLD_FRAMEWORK_PATH="$PWD/.runtime/build-apple/llama.xcframework/macos-arm64_x86_64"
"$bin/WorkbenchChecks" "$model" phrases fixtures/phrase-dev.jsonl .build/phrases.jsonl
python3 scripts/score-phrases.py fixtures/phrase-dev.jsonl .build/phrases.jsonl ${2:+"$2"}
