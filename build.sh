#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/cache dist
app='dist/MacBook Mic.app'
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Assets/AppIcon.icns "$app/Contents/Resources/"
plutil -lint Info.plist
cp Info.plist "$app/Contents/"
for arch in arm64 x86_64; do
    xcrun swiftc -swift-version 5 -target "${arch}-apple-macos13.0" -O \
        -module-cache-path .build/cache Sources/*.swift -o ".build/MacBookMic-$arch"
done
lipo -create .build/MacBookMic-arm64 .build/MacBookMic-x86_64 -output "$app/Contents/MacOS/MacBookMic"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --verbose=2 "$app"
(
    cd dist
    archive="$(mktemp -d ../.build/archive.XXXXXX)"
    zip -q -X "$archive/MacBookMic.zip" "MacBook Mic.app/Contents/"{Info.plist,MacOS/MacBookMic,Resources/AppIcon.icns,_CodeSignature/CodeResources}
    zip -q -X -j "$archive/MacBookMic.zip" ../LICENSE
    mv "$archive/MacBookMic.zip" .
    rmdir "$archive"
    shasum -a 256 MacBookMic.zip > SHA256SUMS
)
file "$app/Contents/MacOS/MacBookMic"
