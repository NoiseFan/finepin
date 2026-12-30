#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Run only the synthetic line harness. No event posting or screen capture.
mkdir -p .build
temp=$(mktemp -d .build/line-test.XXXXXXXX)
trap 'rm -rf "$temp"' EXIT
app="$temp/LineSmoke.app/Contents"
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
    sed 's/NSPasteboard\.general/LineSmoke.board/g' "Sources/$name.swift" > "$temp/$name.swift"
done
if grep -Eq 'AXIsProcessTrusted|CGWindowList|postToPid|SCShareableContent|NSPasteboard\.general' "$temp"/*.swift; then
    echo 'Unexpected live adapter in the detached fixture.' >&2
    exit 1
fi

if grep -nE 'precondition|fatalError|assert(ionFailure)?\(|[][:alnum:]_)}]!([^=]|$)|func main\(.*\)[^{]*throws' \
    Tests/LineSmoke.swift Tests/Showcase/{LineAngleChecks,LineBoundaryChecks,EllipseChecks,FreehandChecks,ShotToolbarAlbum}.swift; then
    echo 'Line fixtures must throw and clean up before exiting.' >&2
    exit 1
fi
xcrun swiftc -swift-version 6 -warnings-as-errors -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    Sources/FinepinCore/*.swift Sources/{EditorCanvas+Text,PinControls,SelectionSizeControl}.swift \
    Sources/{ShapeStyleControls,ShotIcons,ShotToolbar,ScrollRegionPNG,ScrollPreviewView,WindowActionsView}.swift "$temp"/*.swift \
    Tests/LineSmoke.swift Tests/Showcase/{LineAngleChecks,LineBoundaryChecks,EllipseChecks,FreehandChecks,ShotToolbarAlbum}.swift \
    -o "$app/MacOS/LineSmoke"
for language in en zh-Hans; do
    for scale in 1 2; do
        directory="$temp/album/$language/${scale}x"
        mkdir -p "$directory"
        "$app/MacOS/LineSmoke" "$directory" "$scale" -AppleLanguages "($language)"
    done
done
mkdir -p .build/line
cp -R "$temp/album/" .build/line/
