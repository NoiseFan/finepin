#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=.build/text-editing
mkdir -p "$out"
temp=$(mktemp -d .build/text-editing.XXXXXXXX)
trap 'rm -rf "$temp"' EXIT

# Only synthetic events on detached views. Never link the app entry point or
# window controllers, and substitute a unique board for both text defaults.
for name in EditorCanvas AnnotationTextView; do
    sed 's/NSPasteboard\.general/TextEditingShowcase.board/g' "Sources/$name.swift" > "$temp/$name.swift"
done
sources=(
    Sources/FinepinCore/{AnnotationHandoff,ArrowGeometry,EllipseGeometry,StepAnnotation,StepBadge,StepLegend,FreehandGeometry,EditorDocument,LongImageExport,MosaicSource}.swift
    Sources/FinepinCore/{ScreenshotFile,ShapeGesture,ShapeMarkup,ShotToolbarModel,TextAnnotation}.swift
    Sources/EditorCanvas+Text.swift "$temp"/*.swift Tests/Showcase/TextEditingShowcase.swift
)
if grep -Eq 'AXIsProcessTrusted|CGWindowList|postToPid|SCShareableContent|\.general([^[:alnum:]_]|$)' "${sources[@]}"; then
    echo 'Unexpected live adapter in text editing tests.' >&2
    exit 1
fi
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    "${sources[@]}" -o "$temp/TextEditingShowcase"
mkdir -p "$temp/album"
"$temp/TextEditingShowcase" "$temp/album" "$temp"
cp "$temp/album/"*.png "$out/"
printf 'Offscreen examples written to %s\n' "$out"
