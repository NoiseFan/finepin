#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p .build
temp=$(mktemp -d .build/number-input.XXXXXXXX)
trap 'rm -rf "$temp"' EXIT
app="$temp/NumberInputTest.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp -R Resources/{en.lproj,zh-Hans.lproj,icon} "$app/Resources/"
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    Sources/FinepinCore/*.swift Sources/{CaptureSettingsView,NumberInput,PinModeMenu,ShapeStyleControls,ShotIcons}.swift \
    Tests/Showcase/NumberInputTest.swift -o "$app/MacOS/NumberInputTest"
"$app/MacOS/NumberInputTest" -AppleLanguages "(en)"
