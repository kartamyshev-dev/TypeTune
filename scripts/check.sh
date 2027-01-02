#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
python3 scripts/make-layout-dev.py --check
python3 scripts/score-phrases.py --check
python3 -m unittest discover -q -s Checks/Punctuation
swift run TypeTuneChecks
if [ "$(uname -s)" = Darwin ]; then
    swiftc -swift-version 5 Sources/TypeTuneApp/InputSources.swift Sources/TypeTuneApp/ShortcutRegistration.swift Sources/TypeTuneApp/KeyType/*.swift \
        Checks/WebApps/*.swift -o .build/TypeTuneWebAppChecks
    .build/TypeTuneWebAppChecks
    # The app itself has no checks of its own here: at least it compiles.
    test ! -d .runtime/build-apple || swift build --product TypeTune
fi
case "${1:-}" in
    "") exit 0 ;;
    --models) ;;
    *) echo "Использование: $0 [--models]" >&2; exit 64 ;;
esac
swift build -c release --product WorkbenchChecks
swift build -c release --product ModelBench
bin=$(swift build -c release --show-bin-path)
app=dist/TypeTune.app
codesign --verify --deep --strict "$app"
cmp ThirdPartyNotices/KeyType-LICENSE.txt "$app/Contents/Resources/KeyType-LICENSE.txt"
cmp ThirdPartyNotices/llama.cpp-LICENSE.txt "$app/Contents/Resources/llama.cpp-LICENSE.txt"
export DYLD_FRAMEWORK_PATH="$PWD/$app/Contents/Frameworks"

# An invalid expected source must fail before loading a model.
fixture=$(mktemp)
trap 'rm -f -- "$fixture"' EXIT
cat > "$fixture" <<'INVALID'
{"id":"invalid","group":"ru","category":"context","context":"Это дело моих ","typed":"her","alternate":"рук","source":"en","expected":"switch","expectedText":"рук","expectedSource":"en"}
INVALID
if output=$("$bin/ModelBench" evaluate missing.gguf "$fixture" 2>&1); then
    echo "Принята неверная разметка." >&2
    exit 1
fi
printf '%s\n' "$output" | grep -q 'Некорректный пример в строке 1'
echo "Неверная разметка отклонена до загрузки модели."
"$bin/WorkbenchChecks" broken

for size in 0.8B 2B; do
    model=".models/Qwen3.5-$size-Base.i1-Q4_K_M.gguf"
    echo "Qwen3.5 $size"
    test -f "$model" || { echo "Сначала выполните scripts/fetch-model.sh $size" >&2; exit 1; }
    "$bin/WorkbenchChecks" "$model"
    result=$(printf 'Это дело моих her\n' | "$bin/ModelBench" check "$model" en)
    printf '%s\n' "$result" | python3 -c 'import json, sys; sys.exit(json.load(sys.stdin)["choice"] != "switch")'
    echo "CLI выбрал смену раскладки."
done
