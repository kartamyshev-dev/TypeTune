#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
case "${1:-}" in
  0.8B)
    revision=0adcee13f1a32c38fdbdb93e21d57e76b5640836
    digest=9acb4d284d936bb7f03e618d79f10bc002a4c2087c785b69e696ff7205fffc43 ;;
  2B)
    revision=209c5e51cc8ceee9b70facbcf36c57d7968ba543
    digest=e3daa3f6e5ed8de264fc6e4128713ae1eb0c2649ad69b83f97bfc6a6ddca3da8 ;;
  *) echo "Использование: $0 0.8B|2B" >&2; exit 64 ;;
esac
mkdir -p .models
name="Qwen3.5-$1-Base.i1-Q4_K_M.gguf"
file=".models/$name"
check_file() {
  printf '%s  %s\n' "$digest" "$1" | shasum -a 256 -c -
}
if test -f "$file"; then check_file "$file"; exit; fi
part=$(mktemp ".models/$name.XXXXXX")
trap 'rm -f -- "$part"' EXIT
curl --proto '=https' --fail --location --retry 3 --silent --show-error \
  "https://huggingface.co/mradermacher/Qwen3.5-$1-Base-i1-GGUF/resolve/$revision/$name" -o "$part"
check_file "$part"
mv "$part" "$file"
printf '%s\n' "$file"
