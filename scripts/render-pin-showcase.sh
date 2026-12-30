#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir="${1:-.build/pin-showcase}"
mkdir -p "$dir"
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
app="$temp/PinAlbum.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp -R Resources/en.lproj Resources/zh-Hans.lproj Resources/icon "$app/Resources/"
# Strict input allowlist. No capture controllers, event hosts or windows.
xcrun swiftc -swift-version 6 -parse-as-library \
    Sources/FinepinCore/{ShotToolbarModel,PinPlacement,ScreenshotFile}.swift \
    Sources/{PinControls,ShotIcons,ShotToolbar}.swift \
    Tests/Showcase/{LakeScene,PinAlbum}.swift -o "$app/MacOS/PinAlbum"
"$app/MacOS/PinAlbum" "$dir"
