#!/bin/zsh
set -eu
cd "${0:A:h}"

app="$PWD/dist/Offload Deck.app"
iconset="$PWD/.build/AppIcon.iconset"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$iconset"
for size in 16 32 128 256 512; do
    sips -Z "$size" Resources/AppIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -Z "$((size * 2))" Resources/AppIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp LICENSE "$app/Contents/Resources/LICENSE"
xcrun swiftc -target arm64-apple-macos14.0 -swift-version 5 -O \
    -module-cache-path "$PWD/.build/ModuleCache" \
    Sources/*.swift -o "$app/Contents/MacOS/OffloadDeck"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
archive="$PWD/dist/Offload-Deck-${version}-arm64.zip"
rm -f "$archive"
ditto -c -k --norsrc --keepParent "$app" "$archive"
print -r -- "$app"
print -r -- "$archive"
