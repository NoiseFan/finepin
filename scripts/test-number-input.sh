#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p .build
temp=$(mktemp -d .build/number-input.XXXXXXXX)
trap 'rm -rf "$temp"' EXIT
app="$temp/NumberInputTest.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp -R Resources/{en.lproj,zh-Hans.lproj,icon} "$app/Resources/"
# Only generated images and private pasteboard input. Exclude window discovery,
# capture, app launch and live scrolling adapters from the overlay fixture.
{
    printf 'import AppKit\nextension ScrollWheel {\n'
    sed -n '/^    static func manualInput(/,/^    }$/p' Sources/ScrollWheelDelivery.swift
    printf '}\n'
} > "$temp/ScrollInput.swift"
sed -e '/^    var hasAccess:/s/ = .*//' -e '/^    var mode:/s/ = .*//' \
    -e '/^    var makeSession:/,/^    }$/{ /^    var makeSession:/!d; s/ = .*//; }' \
    Sources/ScrollRegionCapture.swift > "$temp/ScrollRegionCapture.swift"
for name in RegionSelectionOverlay EditorCanvas AnnotationTextView; do
    sed 's/NSPasteboard\.general/NumberInputTest.board/g' "Sources/$name.swift" > "$temp/$name.swift"
done
# Use synthetic screen sizes with the real window lifetime and show()/reload().
# Suppress presentation and activation, and expose the window to the fixture.
sed -e '/NSApp.activate(/d' -e '/window.makeKeyAndOrderFront(/d' -e '/window.deminiaturize(/d' \
    -e 's/window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame/NumberInputTest.visibleFrame/g' \
    Sources/CaptureSettingsWindow.swift > "$temp/CaptureSettingsWindow.swift"
cat >> "$temp/CaptureSettingsWindow.swift" <<'SWIFT'
extension CaptureSettingsWindow {
    var fixtureWindow: NSWindow { window }
}
SWIFT
if grep -Eq 'NSApp\.activate|makeKeyAndOrderFront|deminiaturize|orderFront|AXIsProcessTrusted|CGWindowList|postToPid|SCShareableContent|NSPasteboard\.general' "$temp"/*.swift; then
    echo 'Unexpected live adapter in the detached fixture.' >&2
    exit 1
fi
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    Sources/FinepinCore/*.swift Sources/{CaptureSettingsView,NumberInput,PinModeMenu,ShapeStyleControls,ShotIcons}.swift \
    Sources/{EditorCanvas+Text,PinControls,SelectionSizeControl,ShotToolbar,ScrollRegionPNG,ScrollPreviewView}.swift \
    "$temp"/*.swift Tests/Showcase/{NumberInputTest,DefaultTextStyleTest}.swift -o "$app/MacOS/NumberInputTest"
"$app/MacOS/NumberInputTest" -AppleLanguages "(en)"
