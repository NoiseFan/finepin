#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Detached production controls, programmatic images and an in-memory color sink.
out=.build/capture-waiting
mkdir -p .build
temp=$(mktemp -d .build/capture-waiting.XXXXXXXX)
trap 'rm -rf "$temp"' EXIT
app="$temp/CaptureWaitingSmoke.app/Contents"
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
    sed -e 's/NSPasteboard\.general/CaptureWaitingSmoke.forbiddenBoard/g' \
        -e 's/to pasteboard: NSPasteboard/to pasteboard: WaitingBoard/g' \
        "Sources/$name.swift" > "$temp/$name.swift"
done
core=()
for source in Sources/FinepinCore/*.swift; do
    if [[ "$source" == Sources/FinepinCore/MagnifierCore.swift ]]; then
        sed 's/to pasteboard: NSPasteboard/to pasteboard: WaitingBoard/g' "$source" > "$temp/MagnifierCore.swift"
    else
        core+=("$source")
    fi
done
if grep -Eq 'AXIsProcessTrusted|CGWindowList|postToPid|SCShareableContent|NSPasteboard\.general' "$temp"/*.swift; then
    echo 'Unexpected live adapter in the detached fixture.' >&2
    exit 1
fi

xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    "${core[@]}" Sources/{EditorCanvas+Text,PinControls,SelectionSizeControl}.swift \
    Sources/{ShapeStyleControls,ShotIcons,ShotToolbar,ScrollRegionPNG,ScrollPreviewView}.swift "$temp"/*.swift \
    Tests/Showcase/{CaptureWaitingSmoke,LakeScene}.swift \
    -o "$app/MacOS/CaptureWaitingSmoke"
for language in en zh-Hans; do
    for scale in 1 2; do
        directory="$temp/album/$language/${scale}x"
        mkdir -p "$directory"
        "$app/MacOS/CaptureWaitingSmoke" "$directory" "$scale" -AppleLanguages "($language)"
    done
done
mkdir -p "$out"
cp -R "$temp/album/" "$out/"
printf 'Offscreen examples written to %s\n' "$out"
