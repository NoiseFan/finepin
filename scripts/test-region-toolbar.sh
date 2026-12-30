#!/bin/bash
set -euo pipefail

# The legacy host inspects desktop window metadata and can activate apps.
# Only an isolated fixture-only desktop with prior authorization may run it.
# The overlap probe is intentionally unavailable regardless of authorization.
if [[ "${FINEPIN_AUTHORIZED_FIXTURE_DESKTOP:-0}" != 1 || "${FINEPIN_CONFIRM_OVERLAP:-0}" == 1 ]]; then
    printf '%s\n' 'BLOCKED: use scripts/test-pin-isolated.sh for desktop-free validation.' >&2
    exit 3
fi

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
