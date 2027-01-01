#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

root="${FINEPIN_BUILD_ROOT:-.build}"
mkdir -p "$root"
temp=$(mktemp -d "$root/ime-escape.XXXXXXXX")
trap 'rm -rf "$temp"' EXIT

# Never send the known missing selector to AppKit, even in the negative case.
if grep -Eq 'super[.]cancelOperation' Sources/AnnotationTextView.swift; then
    echo 'Unsafe cancelOperation fallback in AnnotationTextView.' >&2
    exit 1
fi
for name in EditorCanvas AnnotationTextView; do
    sed 's/NSPasteboard\.general/IMEChecks.board/g' "Sources/$name.swift" > "$temp/$name.swift"
done
sources=(
    Sources/FinepinCore/{AnnotationHandoff,ArrowGeometry,EllipseGeometry,StepAnnotation,StepBadge,StepLegend,FreehandGeometry,EditorDocument,LongImageExport,MosaicSource}.swift
    Sources/FinepinCore/{ScreenshotFile,ShapeGesture,ShapeMarkup,ShotToolbarModel,TextAnnotation}.swift
    Sources/EditorCanvas+Text.swift "$temp"/*.swift Tests/Showcase/IMEChecks.swift
)
if grep -nE 'NSPasteboard|CGWindowList|CGEvent\(|\.activate\(|orderFront|makeKeyAndOrderFront|postToPid|postEvent|sendEvent|SCShareableContent|AXUIElement' "${sources[@]}"; then
    echo 'Unexpected live adapter in IME checks.' >&2
    exit 1
fi
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    -module-cache-path "${FINEPIN_MODULE_CACHE_PATH:-$temp/cache}" -warnings-as-errors \
    "${sources[@]}" -o "$temp/IMEChecks"
"$temp/IMEChecks"
