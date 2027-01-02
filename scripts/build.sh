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
install -m 644 ThirdPartyNotices/llama.cpp-LICENSE.txt "$contents/Resources/llama.cpp-LICENSE.txt"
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
# The hardened runtime: a program started with DYLD_INSERT_LIBRARIES would run inside TypeTune, with its right to see the keys. A certificate of one's own has no team, by
# which macOS would know llama.framework for ours: hence the entitlement.
plutil -lint Config/TypeTune.entitlements
if test -f "$keychain" && test -f "$signing/kc-pass"; then
    # On standard input: arguments of a command are seen by every program of this Mac.
    printf 'unlock-keychain -p "%s" "%s"\n' "$(cat "$signing/kc-pass")" "$keychain" | security -i
    set -- --sign "TypeTune Local Signing" --keychain "$keychain"
else
    set -- --sign -
fi
codesign --force "$@" --options runtime --timestamp=none "$contents/Frameworks/llama.framework"
codesign --force "$@" --options runtime --entitlements Config/TypeTune.entitlements --timestamp=none "$app"
codesign --verify --deep --strict "$app"
echo "Готово — $app"
