#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir="${1:-.build/scroll-preview}"
mkdir -p "$dir" .build
temp=$(mktemp -d .build/scroll-preview-test.XXXXXXXX)
trap 'rm -rf "$temp"' EXIT
app="$temp/ScrollPreviewAlbum.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp -R Resources/en.lproj Resources/zh-Hans.lproj Resources/icon "$app/Resources/"
# Only synthetic pixels and detached controls. No capture or application host.
xcrun swiftc -swift-version 6 -parse-as-library \
    Sources/FinepinCore/{ShotToolbarModel,ScrollPreview,ScreenshotFile}.swift \
    Sources/{ShotIcons,ShotToolbar,ScrollPreviewView}.swift \
    Tests/Showcase/ScrollPreviewAlbum.swift -o "$app/MacOS/ScrollPreviewAlbum"
"$app/MacOS/ScrollPreviewAlbum" "$dir" -AppleLanguages '(en)'
"$app/MacOS/ScrollPreviewAlbum" "$dir" -AppleLanguages '(zh-Hans)'
