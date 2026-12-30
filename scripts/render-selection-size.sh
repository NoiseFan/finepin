#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir=".build/selection-size"
mkdir -p "$dir"
# Offscreen allowlist only. No app entry point, controller, window or event host.
xcrun swiftc -swift-version 6 -parse-as-library \
    Sources/FinepinCore/{SelectionSize,ScreenshotFile}.swift \
    Sources/FinepinCore/{ShapeGesture,ShapeMarkup,ArrowGeometry,TextAnnotation,AnnotationHandoff,MosaicSource,EditorDocument}.swift \
    Sources/SelectionSizeControl.swift Tests/Showcase/LakeScene.swift \
    Tests/Showcase/SelectionSizeShowcase.swift -o "$dir/SelectionSizeShowcase"
"$dir/SelectionSizeShowcase" "$dir"
