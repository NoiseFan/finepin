#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Exercise the detached overlay and its actual localized SVG buttons. No app
# launch, window, live screen source, system input or general pasteboard.
out=.build/toolbar
render=false
if [[ $# == 1 && "$1" == --render ]]; then
    render=true
elif [[ $# != 0 ]]; then
    printf 'Usage: %s [--render]\n' "$0" >&2
    exit 2
fi
mkdir -p .build
temp=$(mktemp -d .build/toolbar-test.XXXXXXXX)
trap 'rm -rf "$temp"' EXIT
app="$temp/ShotToolbarLayoutSmoke.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources" "$temp/album"
cp -R Resources/{en.lproj,zh-Hans.lproj,icon} "$app/Resources/"
# As in test-scroll-region.sh, omit the live scroll adapters. A click may
# reach the fixture's onScroll callback but cannot start a real session.
{
    printf 'import AppKit\nextension ScrollWheel {\n'
    sed -n '/^    static func manualInput(/,/^    }$/p' Sources/ScrollWheelDelivery.swift
    printf '}\n'
} > "$temp/ScrollInput.swift"
sed -e '/^    var hasAccess:/s/ = .*//' -e '/^    var mode:/s/ = .*//' \
    -e '/^    var makeSession:/,/^    }$/{ /^    var makeSession:/!d; s/ = .*//; }' \
    Sources/ScrollRegionCapture.swift > "$temp/ScrollRegionCapture.swift"
for name in RegionSelectionOverlay EditorCanvas AnnotationTextView; do
    sed 's/NSPasteboard\.general/ShotToolbarLayoutSmoke.board/g' "Sources/$name.swift" > "$temp/$name.swift"
done
if grep -Eq 'AXIsProcessTrusted|CGWindowList|postToPid|SCShareableContent|NSPasteboard\.general' "$temp"/*.swift; then
    echo 'Unexpected live adapter in the detached fixture.' >&2
    exit 1
fi

xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    Sources/FinepinCore/*.swift Sources/{EditorCanvas+Text,PinControls,SelectionSizeControl}.swift \
    Sources/{ShapeStyleControls,ShotIcons,ShotToolbar,ScrollRegionPNG,ScrollPreviewView}.swift "$temp"/*.swift \
    Tests/ShotToolbarLayoutSmoke.swift Tests/Showcase/{LakeScene,PinEntryChecks,ShotToolbarAlbum}.swift \
    -o "$app/MacOS/ShotToolbarLayoutSmoke"
for language in en zh-Hans; do
    for scale in 1 2; do
        directory="$temp/album/$language/${scale}x"
        mkdir -p "$directory"
        "$app/MacOS/ShotToolbarLayoutSmoke" "$directory" "$scale" -AppleLanguages "($language)"
    done
done
test "$(find Resources/icon -maxdepth 1 -type f -name '*.svg' | wc -l | tr -d ' ')" -eq 22
echo "SHOT_TOOLBAR_RESOURCE_PASS count=22"
mkdir -p "$out"
cp -R "$temp/album/" "$out/"
if [[ "$render" == true ]]; then
    mkdir -p E2E/ShotToolbar
    cp "$temp/album/en/2x/"*.png E2E/ShotToolbar/
fi
printf 'Offscreen examples written to %s\n' "$out"
