#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

out=.build/shape-controls
if [[ $# == 1 && "$1" == --render ]]; then
    out=E2E/ShapeControls
elif [[ $# != 0 ]]; then
    printf 'Usage: %s [--render]\n' "$0" >&2
    exit 2
fi
mkdir -p .build
temp=$(mktemp -d .build/shape-controls.XXXXXXXX)
trap 'rm -rf "$temp"' EXIT

# Keep the production canvas and input handlers, replacing only the default
# pasteboard. No overlay host, capture adapter, window or app entry point.
for name in EditorCanvas AnnotationTextView; do
    sed 's/NSPasteboard\.general/ShapeControlShowcase.board/g' "Sources/$name.swift" > "$temp/$name.swift"
done
sources=(
    Sources/FinepinCore/{AnnotationHandoff,ArrowGeometry,EllipseGeometry,StepAnnotation,StepBadge,StepLegend,FreehandGeometry,EditorDocument,LongImageExport,MosaicSource}.swift
    Sources/FinepinCore/{ScreenshotFile,ShapeGesture,ShapeMarkup,ShotToolbarModel,TextAnnotation}.swift
    Sources/EditorCanvas+Text.swift "$temp"/*.swift
    Tests/Showcase/{LakeScene,ShapeControlShowcase}.swift
)
if grep -Eq 'AXIsProcessTrusted|CGWindowList|postToPid|SCShareableContent|\.general([^[:alnum:]_]|$)' "${sources[@]}"; then
    echo 'Unexpected live adapter in shape control tests.' >&2
    exit 1
fi
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    "${sources[@]}" -o "$temp/ShapeControlShowcase"
mkdir -p "$temp/album"
"$temp/ShapeControlShowcase" "$temp/album" "$temp"
mkdir -p "$out"
cp "$temp/album/"*.png "$out/"
printf 'Offscreen examples written to %s\n' "$out"
