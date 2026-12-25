#!/bin/zsh
set -euo pipefail
umask 022
output=$1
identity=$2
bin=.build/release
stage=$(mktemp -d "${TMPDIR%/}/diskwear-bundle.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
pair="$stage/pair"
app="$pair/Disk Wear.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$stage/AppIcon.iconset"
cp "$bin/DiskWearApp" "$app/Contents/MacOS/"
cp "$bin/diskwear" "$pair/"
cp Resources/Info.plist "$app/Contents/"
swift Packaging/icon.swift "$stage/AppIcon.iconset"
iconutil -c icns "$stage/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign "$identity" --timestamp=none --identifier local.diskwear.cli "$pair/diskwear"
codesign --force --sign "$identity" --timestamp=none "$app"
zsh Packaging/inventory.zsh "$pair" "${3:-}"
mkdir -p "$output"
if [[ -d "$output/Disk Wear.app" ]]; then rm -r -- "$output/Disk Wear.app"; fi
mv "$app" "$output/"
mv -f "$pair/diskwear" "$output/"
zsh Packaging/inventory.zsh "$output" "${3:-}"
