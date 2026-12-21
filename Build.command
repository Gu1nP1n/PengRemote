#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
work=$(mktemp -d "$PWD/.build/package.XXXXXX")
app="$work/PengRemote.app"
res="$app/Contents/Resources"
icons="$work/PengRemote.iconset"
mkdir -p "$app/Contents/MacOS" "$res" "$icons"
cp macOS/Info.plist "$app/Contents/"
mkdir -p "$res/assets"
printf "%s\n" "Required Notice: Copyright 2026 Gu1nP1n" > "$res/NOTICE"
cp LICENSE index.html remote.js remote.css app.webmanifest "$res/"
cp assets/{favicon.ico,favicon-16.png,favicon-32.png,favicon-48.png,favicon-192.png,penguin.svg,apple-touch-icon.png,icon.png,touch-152.png,touch-167.png} "$res/assets/"
for side in 16 32 128 256 512; do
    sips -z "$side" "$side" assets/icon.png --out "$icons/icon_${side}x${side}.png" >/dev/null
    if [[ $side -le 512 ]]; then
        double=$((side * 2))
        sips -z "$double" "$double" assets/icon.png --out "$icons/icon_${side}x${side}@2x.png" >/dev/null
    fi
done
iconutil -c icns "$icons" -o "$res/PengRemote.icns"
swiftc -O -target "$(uname -m)-apple-macosx13.0" macOS/*.swift -o "$app/Contents/MacOS/PengRemote"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ -e PengRemote.app ]]; then
    mv PengRemote.app "$work/previous.app"
fi
mv "$app" .
echo "Готово: $PWD/PengRemote.app"
