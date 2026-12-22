#!/bin/bash
# Usage: scripts/dmg.sh PengRemote.app output.dmg
# Finder arranges the window, so macOS may ask for permission to control it.
set -euo pipefail
app="$1" output="$2"
root="$(cd "$(dirname "$0")/.." && pwd)"
volume="PengRemote $(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
[[ ! -e "/Volumes/$volume" ]] || { echo "Сначала извлеките диск $volume" >&2; exit 1; }
[[ ! -e "$output" ]] || { echo "Файл $output уже есть" >&2; exit 1; }
mkdir -p "$root/.build"
work=$(mktemp -d "$root/.build/dmg.XXXXXX")
mounted=""
trap '[[ -z "$mounted" ]] || hdiutil detach -quiet -force "/Volumes/$volume" || true; rm -rf -- "$work"' EXIT
mkdir -p "$work/files/.background"
ditto "$app" "$work/files/PengRemote.app"
ln -s /Applications "$work/files/Applications"
swift "$root/scripts/DiskBackground.swift" "$work"
tiffutil -cathidpicheck "$work/background.png" "$work/background@2x.png" -out "$work/files/.background/background.tiff" >/dev/null
hdiutil create -quiet -volname "$volume" -srcfolder "$work/files" -fs HFS+ -format UDRW "$work/draft.dmg"
hdiutil attach -quiet -readwrite -noautoopen "$work/draft.dmg"
mounted=yes
osascript - "$volume" <<'SCRIPT'
on run argv
with timeout of 90 seconds
    tell application "Finder"
        tell disk (item 1 of argv)
            open
            set view to container window
            set current view of view to icon view
            set toolbar visible of view to false
            set statusbar visible of view to false
            set bounds of view to {200, 120, 840, 648}
            set options to icon view options of view
            set arrangement of options to not arranged
            set icon size of options to 112
            set text size of options to 13
            set background picture of options to file ".background:background.tiff"
            set extension hidden of item "PengRemote.app" to true
            set position of item "PengRemote.app" of view to {170, 205}
            set position of item "Applications" of view to {470, 205}
            update without registering applications
            delay 2
            close
        end tell
    end tell
end timeout
end run
SCRIPT
for _ in 1 2 3 4 5 6 7 8 9 10; do [[ -s "/Volumes/$volume/.DS_Store" ]] && break; sleep 1; done
[[ -s "/Volumes/$volume/.DS_Store" ]] || { echo "Finder не сохранил вид окна" >&2; exit 1; }
# The volume uses the app icon.
cp "$app/Contents/Resources/PengRemote.icns" "/Volumes/$volume/.VolumeIcon.icns"
xcrun SetFile -a C "/Volumes/$volume"
sync
hdiutil detach -quiet "/Volumes/$volume"
mounted=""
hdiutil convert -quiet "$work/draft.dmg" -format UDZO -o "$output"
