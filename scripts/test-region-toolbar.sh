#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
app="$temp/RegionToolbarSmoke.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp -R Resources/*.lproj Resources/icon "$app/Resources/"
plutil -create xml1 "$app/Info.plist"
plutil -insert CFBundleIdentifier -string dev.finepin.region-toolbar-smoke "$app/Info.plist"
plutil -insert CFBundleExecutable -string RegionToolbarSmoke "$app/Info.plist"
plutil -insert CFBundlePackageType -string APPL "$app/Info.plist"
sources=()
for source in Sources/*.swift; do
    if [[ "$source" != "Sources/main.swift" ]]; then
        sources+=("$source")
    fi
done
xcrun swiftc -swift-version 6 -parse-as-library Sources/FinepinCore/*.swift \
    "${sources[@]}" Tests/RegionToolbarSmoke.swift Tests/EditorSmoke.swift Tests/RectangleSmoke.swift Tests/ArrowSmoke.swift Tests/TextSmoke.swift Tests/TextOutputReference.swift \
    Tests/FinepinCoreTests/MosaicReference.swift Tests/MosaicSmoke.swift Tests/PinSmoke.swift -o "$app/MacOS/RegionToolbarSmoke"
"$app/MacOS/RegionToolbarSmoke"
