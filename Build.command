#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
# Sparkle is pinned by version and checksum. It is downloaded once.
sparkle=.build/Sparkle-2.11.0
if [[ ! -d "$sparkle" ]]; then
    download=$(mktemp -d "$PWD/.build/sparkle.XXXXXX")
    curl -fsSL --retry 2 -o "$download/sparkle.tar.xz" https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-2.11.0.tar.xz
    echo "34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e  $download/sparkle.tar.xz" | shasum -a 256 -c -
    mkdir "$download/files"
    tar -xJf "$download/sparkle.tar.xz" -C "$download/files"
    mv "$download/files" "$sparkle"
fi
work=$(mktemp -d "$PWD/.build/package.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
app="$work/PengRemote.app"
res="$app/Contents/Resources"
icons="$work/PengRemote.iconset"
mkdir -p "$app/Contents/MacOS" "$res" "$icons"
cp macOS/Info.plist "$app/Contents/"
mkdir -p "$res/assets"
cp -R macOS/{ru,en}.lproj "$res/"
printf "%s\n" "Required Notice: Copyright 2026 Gu1nP1n" > "$res/NOTICE"
cp LICENSE index.html remote.js remote.css app.webmanifest "$res/"
cp assets/{favicon.ico,favicon-16.png,favicon-32.png,favicon-48.png,favicon-192.png,penguin.svg,apple-touch-icon.png,icon.png,touch-152.png,touch-167.png} "$res/assets/"
swift scripts/AppIcon.swift assets/icon.png "$icons"
iconutil -c icns "$icons" -o "$res/PengRemote.icns"
swiftc -O -target "$(uname -m)-apple-macosx13.0" macOS/*.swift \
    -F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks -o "$app/Contents/MacOS/PengRemote"
framework="$app/Contents/Frameworks/Sparkle.framework"
mkdir -p "$app/Contents/Frameworks"
ditto "$sparkle/Sparkle.framework" "$framework"
cp "$sparkle/LICENSE" "$res/Sparkle-LICENSE"
# A constant certificate lets macOS recognize every build as the same app and keep its permissions.
identity="${PENG_SIGN_IDENTITY:-PengRemote Signing (Gu1nP1n)}"
if ! security find-certificate -c "$identity" >/dev/null 2>&1; then
    echo "Сертификат «$identity» не найден. Подпись будет локальной, после каждой сборки доступ нужно выдавать заново." >&2
    identity="-"
fi
for part in XPCServices/Downloader.xpc XPCServices/Installer.xpc Autoupdate Updater.app; do
    codesign --force --sign "$identity" "$framework/Versions/B/$part"
done
codesign --force --sign "$identity" "$framework"
codesign --force --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
# Swap complete bundles on the same volume. The old bundle is now in the
# temporary directory, which the EXIT trap removes even on a failed build.
if [[ -L PengRemote.app ]]; then
    echo "PengRemote.app — символическая ссылка. Замена отменена." >&2
    exit 1
elif [[ -e PengRemote.app ]]; then
    expected=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
    current=$(plutil -extract CFBundleIdentifier raw PengRemote.app/Contents/Info.plist)
    [[ "$current" == "$expected" ]] || { echo "Другой идентификатор приложения. Замена отменена." >&2; exit 1; }
    swift -e '
        import Darwin
        guard renamex_np(CommandLine.arguments[1], CommandLine.arguments[2], UInt32(RENAME_SWAP)) == 0 else {
            perror("renamex_np")
            exit(1)
        }
    ' "$app" "$PWD/PengRemote.app"
else
    mv "$app" "$PWD/PengRemote.app"
fi
echo "Готово: $PWD/PengRemote.app"
