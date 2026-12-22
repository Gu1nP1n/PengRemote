#!/bin/bash
# Usage: scripts/release.sh notes.md
# Builds the DMG and the signed update feed in .build/release. Publishes nothing.
set -euo pipefail
cd "$(dirname "$0")/.."
notes="${1:?Укажите файл с описанием изменений}"
[[ -f "$notes" ]] || { echo "Нет файла $notes" >&2; exit 1; }
security find-certificate -c "PengRemote Signing (Gu1nP1n)" >/dev/null || { echo "Нет сертификата для подписи релиза" >&2; exit 1; }
version=$(plutil -extract CFBundleShortVersionString raw macOS/Info.plist)
build=$(plutil -extract CFBundleVersion raw macOS/Info.plist)
./Build.command
out=.build/release/$version
[[ ! -e "$out" ]] || { echo "Папка $out уже есть. Проверьте и уберите её." >&2; exit 1; }
stage=$(mktemp -d "$PWD/.build/stage.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
ditto PengRemote.app "$stage/PengRemote.app"
ln -s /Applications "$stage/Applications"
mkdir -p "$out"
name="PengRemote-$version-macOS-$(uname -m)"
hdiutil create -quiet -volname PengRemote -srcfolder "$stage" -format UDZO "$out/$name.dmg"
cp "$notes" "$out/$name.md"
# Keep earlier versions in the feed.
if [[ -f docs/appcast.xml ]]; then cp docs/appcast.xml "$out/appcast.xml"; fi
.build/Sparkle-2.11.0/bin/generate_appcast --account PengRemote --embed-release-notes --maximum-deltas 0 \
    --download-url-prefix "https://github.com/Gu1nP1n/PengRemote/releases/download/v$version/" \
    --link https://github.com/Gu1nP1n/PengRemote "$out"
(cd "$out" && shasum -a 256 "$name.dmg" > "$name.dmg.sha256")
echo "Готово: $out, версия $version ($build)"
echo "1. Загрузите DMG и .sha256 в релиз v$version на GitHub."
echo "2. Проверьте загрузку, затем скопируйте $out/appcast.xml в docs/appcast.xml и отправьте коммит."
