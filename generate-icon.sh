#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/AppIcon.iconset
for size in 16 32 128 256 512; do
    for scale in 1 2; do
        suffix=""
        if [[ "$scale" == 2 ]]; then suffix="@2x"; fi
        rsvg-convert -w "$((size * scale))" Assets/AppIcon.svg \
          -o ".build/AppIcon.iconset/icon_${size}x${size}${suffix}.png"
    done
done
iconutil -c icns .build/AppIcon.iconset -o Assets/AppIcon.icns
cp .build/AppIcon.iconset/icon_128x128@2x.png Assets/AppIcon.png
