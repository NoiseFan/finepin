#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
temp=$(mktemp -d .build/selection-size-layout.XXXXXXXX)
trap 'rm -rf "$temp"' EXIT
app="$temp/SelectionSizeLayoutTest.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp -R Resources/{en.lproj,zh-Hans.lproj,icon} "$app/Resources/"
xcrun swiftc -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macosx13.0" \
    Sources/FinepinCore/*.swift Sources/{ShotIcons,SelectionSizeControl}.swift \
    Tests/Showcase/SelectionSizeLayoutTest.swift -o "$app/MacOS/SelectionSizeLayoutTest"
status=0
for language in en zh-Hans; do
    echo "LANGUAGE $language"
    "$app/MacOS/SelectionSizeLayoutTest" -AppleLanguages "($language)" || status=1
done
exit "$status"
