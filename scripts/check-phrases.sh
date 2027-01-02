#!/bin/sh
# The whole-phrase correction on open phrases, word by word as the app does it: scripts/check-phrases.sh <gemma-4-E2B-it-Q4_K_M.gguf> [-v] [SET.jsonl]
# SET: fixtures/phrase-dev.jsonl (130 phrases) or fixtures/tsya-dev.jsonl («тся» and «ться», decision 76).
set -eu
model=${1:?Укажите файл модели Gemma 4 E2B}
model=$(cd "$(dirname "$model")" && pwd)/$(basename "$model")
cd "$(dirname "$0")/.."
verbose=; set=fixtures/phrase-dev.jsonl
for argument in "${2:-}" "${3:-}"; do case $argument in -v) verbose=-v ;; "") ;; *) set=$argument ;; esac; done
swift build -c release --product WorkbenchChecks >&2
bin=$(swift build -c release --show-bin-path)
export DYLD_FRAMEWORK_PATH="$PWD/.runtime/build-apple/llama.xcframework/macos-arm64_x86_64"
"$bin/WorkbenchChecks" "$model" phrases "$set" .build/phrases.jsonl
python3 scripts/score-phrases.py "$set" .build/phrases.jsonl ${verbose:+"$verbose"}
