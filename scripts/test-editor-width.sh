#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="${FINEPIN_BUILD_ROOT:-.build}"
mkdir -p "$root"
temp=$(mktemp -d "$root/editor-width.XXXXXXXX")
trap 'rm -rf "$temp"' EXIT
app="$temp/EditorWidth.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp -R Resources/{en.lproj,zh-Hans.lproj,icon} "$app/Resources/"
for name in EditorCanvas AnnotationTextView; do
    sed 's/NSPasteboard\.general/EditorWidthChecks.board/g' "Sources/$name.swift" > "$temp/$name.swift"
done

# Keep the real editor constraints and NSWindow. Suppress activation, use a
# controlled available frame and disable output in this layout-only fixture.
sed -e '/^        let area = screen?.visibleFrame/c\
        let area = EditorWidthChecks.available' \
    -e 's/NSPasteboard/EditorWidthChecks.DisabledBoard/g' \
    -e '/NSApp.activate(/d' -e '/window.makeKeyAndOrderFront(/d' -e '/window.deminiaturize(/d' \
    -e 's/    private let window: NSWindow/    let window: NSWindow/' \
    -e 's/    private let canvas = EditorCanvas()/    let canvas = EditorCanvas()/' \
    -e '/^    private func deliver(/,/^    }$/c\
    private func deliver(_ output: ShotToolbarOutput) { EditorWidthChecks.unexpectedOutput = true }' \
    Sources/ScreenshotEditor.swift > "$temp/ScreenshotEditor.swift"

checks=Tests/Showcase/EditorWidthChecks.swift
if grep -nE 'precondition|fatalError|assert(ionFailure)?\(|[][:alnum:]_)}]!([^=]|$)|func main\(.*\)[^{]*throws' "$checks" ||
   grep -nE 'NSApp\.activate|orderFront|makeKeyAndOrderFront|CGWindowList|NSPasteboard|SCShareableContent|postToPid' "$checks" "$temp"/*.swift; then
    echo 'Unexpected live adapter or unsafe failure path in editor width fixture.' >&2
    exit 1
fi
xcrun swiftc -swift-version 6 -warnings-as-errors -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    Sources/FinepinCore/*.swift Sources/{EditorCanvas+Text,ShapeStyleControls,ShotIcons,ShotToolbar}.swift \
    "$temp"/*.swift "$checks" -o "$app/MacOS/EditorWidth"
for language in en zh-Hans; do
    "$app/MacOS/EditorWidth" "$temp" -AppleLanguages "($language)"
done
