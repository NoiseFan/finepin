#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
app=.build/Finepin.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
xcrun swiftc -swift-version 6 -module-cache-path .build/ModuleCache \
    Sources/FinepinCore/MenuBarConfiguration.swift Sources/ShotIcons.swift Sources/ShotToolbar.swift Sources/main.swift \
    -o "$app/Contents/MacOS/Finepin"
cp Info.plist "$app/Contents/"
cp -R Resources/*.lproj "$app/Contents/Resources/"
rm -rf "$app/Contents/Resources/icon"
mkdir -p "$app/Contents/Resources/icon"
cp Resources/icon/*.svg "$app/Contents/Resources/icon/"
codesign --force --sign - "$app"
printf '%s\n' "$PWD/$app"
