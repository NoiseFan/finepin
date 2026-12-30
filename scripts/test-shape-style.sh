#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
temp=$(mktemp -d .build/style-test.XXXXXXXX)
trap 'rm -rf "$temp"' EXIT
app="$temp/ShapeStyleAlbum.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp -R Resources/{en.lproj,zh-Hans.lproj,icon} "$app/Resources/"
# Only the model, toolbar and style controls. No window, pasteboard or desktop host.
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macosx13.0" -warnings-as-errors -parse-as-library \
    Sources/FinepinCore/*.swift Sources/{ShapeStyleControls,ShotIcons,ShotToolbar}.swift \
    Tests/Showcase/ShapeStyleAlbum.swift -o "$app/MacOS/ShapeStyleAlbum"
for language in en zh-Hans; do
    for scale in 1 2; do
        out=".build/shape-style/$language/${scale}x"
        mkdir -p "$out"
        "$app/MacOS/ShapeStyleAlbum" "$out" "$scale" -AppleLanguages "($language)"
    done
done
