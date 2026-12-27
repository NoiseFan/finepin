#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
app=.build/Finepin.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
xcrun swiftc -swift-version 6 -module-cache-path .build/ModuleCache \
    Sources/FinepinCore/MenuBarConfiguration.swift Sources/main.swift \
    -o "$app/Contents/MacOS/Finepin"
cp Info.plist "$app/Contents/"
cp -R Resources/*.lproj "$app/Contents/Resources/"
codesign --force --sign - "$app"
printf '%s\n' "$PWD/$app"
