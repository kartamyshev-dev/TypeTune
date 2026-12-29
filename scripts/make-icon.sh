#!/bin/sh
# assets/AppIcon.icns from the rendered key (scripts/render_key.py): AppIcon.png, and AppIconSmall.png with a thicker mark for 16 and 32 px.
set -eu
cd "$(dirname "$0")/../assets"
set_dir=$(mktemp -d)/AppIcon.iconset
mkdir "$set_dir"
for size in 16 32 128 256 512; do
    for scale in 1 2; do
        px=$((size * scale))
        if [ "$px" -le 32 ]; then from=AppIconSmall.png; else from=AppIcon.png; fi
        if [ "$scale" = 2 ]; then name=icon_${size}x${size}@2x.png; else name=icon_${size}x${size}.png; fi
        sips -z "$px" "$px" "$from" --out "$set_dir/$name" > /dev/null
    done
done
iconutil -c icns "$set_dir" -o AppIcon.icns
rm -rf "$(dirname "$set_dir")"
