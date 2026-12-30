#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# The optional album contains only generated artwork and detached controls.
out=.build/scroll-region
if [[ $# == 1 && "$1" == --render ]]; then
    out=E2E/ScrollRegion
elif [[ $# != 0 ]]; then
    printf 'Usage: %s [--render]\n' "$0" >&2
    exit 2
fi
mkdir -p .build
temp=$(mktemp -d .build/scroll-region-test.XXXXXXXX)
trap 'rm -rf "$temp"' EXIT
app="$temp/ScrollRegionSmoke.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources" "$temp/album"
cp -R Resources/en.lproj Resources/zh-Hans.lproj Resources/icon "$app/Resources/"

# Include the native event decoder alone. Omit all desktop discovery,
# per-process posting, live stream and permission adapters.
{
    printf 'import AppKit\nextension ScrollWheel {\n'
    sed -n '/^    static func manualInput(/,/^    }$/p' Sources/ScrollWheelDelivery.swift
    printf '}\n'
} > "$temp/ScrollInput.swift"
# Require explicit injection of all three production defaults in this binary.
sed -e '/^    var hasAccess:/s/ = .*//' -e '/^    var mode:/s/ = .*//' \
    -e '/^    var makeSession:/,/^    }$/{ /^    var makeSession:/!d; s/ = .*//; }' \
    Sources/ScrollRegionCapture.swift > "$temp/ScrollRegionCapture.swift"

# A future call through a text tool or magnifier must fail before accessing
# a pasteboard, even when someone accidentally changes the test inputs.
for name in RegionSelectionOverlay EditorCanvas AnnotationTextView; do
    sed 's/NSPasteboard\.general/ScrollRegionSmoke.forbiddenBoard/g' "Sources/$name.swift" > "$temp/$name.swift"
done
if grep -Eq 'AXIsProcessTrusted|CGWindowList|postToPid|SCShareableContent|NSPasteboard\.general' "$temp"/*.swift; then
    echo 'Unexpected live adapter in the detached fixture.' >&2
    exit 1
fi

xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    Sources/FinepinCore/{AnnotationHandoff,ArrowGeometry,EllipseGeometry,StepAnnotation,StepBadge,StepLegend,FreehandGeometry,EditorDocument,LivePin,LongImageExport,MagnifierCore}.swift \
    Sources/FinepinCore/{MosaicSource,PinPlacement,PinStreamOwner,ScreenshotFile,SelectionSize,ShapeGesture}.swift \
    Sources/FinepinCore/{ShapeMarkup,ShotToolbarModel,TextAnnotation,ScrollCaptureSession,ScrollCaptureSessionClock}.swift \
    Sources/FinepinCore/{ScrollPolicy,ScrollPolicyMotion,ScrollPreview,ScrollStitchMatcher,ScrollStitcher}.swift \
    Sources/FinepinCore/{ScrollStreamFeed,ScrollWheelRouting}.swift \
    Sources/{EditorCanvas+Text,PinControls,ScrollPreviewView,ScrollRegionPNG,SelectionSizeControl}.swift \
    Sources/{ShapeStyleControls,ShotIcons,ShotToolbar}.swift "$temp"/*.swift \
    Tests/Showcase/{LakeScene,ScrollRegionAlbum,SelectionOutlineChecks,PointEditingChecks}.swift Tests/ScrollRegionSmoke.swift \
    -o "$app/MacOS/ScrollRegionSmoke"

for language in en zh-Hans; do
    "$app/MacOS/ScrollRegionSmoke" "$temp/fixtures" "$temp/album" -AppleLanguages "($language)"
done
mkdir -p "$out"
for name in selection preparing automatic paused; do
    cp "$temp/album/$name.png" "$out/$name.png"
done
printf 'Offscreen examples written to %s\n' "$out"
