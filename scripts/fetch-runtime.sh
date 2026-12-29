#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .runtime
cd .runtime
zip=llama-b13335.zip
if ! test -f "$zip"; then
    part=$(mktemp "llama-b13335.XXXXXX")
    trap 'rm -f -- "$part"' EXIT
    curl --proto '=https' -fLsS --retry 3 -o "$part" \
      https://github.com/ggml-org/llama.cpp/releases/download/b13335/llama-b13335-xcframework.zip
else
    part=$zip
fi
printf '%s  %s\n' 1a52bc745dcd7a60ed057714f6243beac1a4f3a1d1347ee9dc075eb591ea99fa "$part" | shasum -a 256 -c -
if test "$part" != "$zip"; then mv "$part" "$zip"; fi
unzip -oq "$zip" 'build-apple/llama.xcframework/macos-arm64_x86_64/llama.framework/*'
