#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

framework=.runtime/build-apple/llama.xcframework/macos-arm64_x86_64/llama.framework
if ! test -f "$framework/llama"; then
    echo "Не найден движок llama. Сначала выполните scripts/fetch-runtime.sh." >&2
    exit 1
fi

app=dist/TypeTune.app
contents="$app/Contents"
if test -L "$app" || { test -e "$app" && test "$(plutil -extract CFBundleIdentifier raw "$contents/Info.plist")" != dev.typetune.workbench; }; then
    echo "Путь $app занят другой сборкой. Сохраните её отдельно." >&2
    exit 1
fi

plutil -lint Config/Info.plist
swift build -c release --product TypeTune
bin=$(swift build -c release --show-bin-path)
rm -rf "$contents/Resources"
mkdir -p "$contents/MacOS" "$contents/Frameworks" "$contents/Resources/ru.lproj"
install -m 644 Config/Info.plist "$contents/Info.plist"
install -m 644 ThirdPartyNotices/KeyType-LICENSE.txt "$contents/Resources/KeyType-LICENSE.txt"
install -m 644 ThirdPartyNotices/Pretype-LICENSE.txt "$contents/Resources/Pretype-LICENSE.txt"
install -m 644 Words/ru.bin "$contents/Resources/ru.bin"
install -m 644 assets/KeyOn.png assets/KeyOff.png "$contents/Resources"
install -m 644 assets/AppIcon.icns "$contents/Resources/AppIcon.icns"
install -m 644 ThirdPartyNotices/ru_RU-LICENSE.txt "$contents/Resources/ru_RU-LICENSE.txt"
install -m 755 "$bin/TypeTune" "$contents/MacOS/TypeTune"
ditto "$framework" "$contents/Frameworks/llama.framework"
# A local self-signed identity keeps the designated requirement (identifier + certificate) the same across
# rebuilds, so macOS keeps Accessibility and Input Monitoring; without it the signature is ad hoc (cdhash).
signing="$HOME/.typetune-signing"
keychain="$signing/typetune-signing.keychain-db"
if test -f "$keychain" && test -f "$signing/kc-pass"; then
    security unlock-keychain -p "$(cat "$signing/kc-pass")" "$keychain"
    codesign --force --sign "TypeTune Local Signing" --keychain "$keychain" --timestamp=none \
        "$contents/Frameworks/llama.framework"
    codesign --force --sign "TypeTune Local Signing" --keychain "$keychain" --timestamp=none "$app"
else
    codesign --force --sign - --timestamp=none "$contents/Frameworks/llama.framework"
    codesign --force --sign - --timestamp=none "$app"
fi
codesign --verify --deep --strict "$app"
echo "Готово — $app"
