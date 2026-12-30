#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir=".build/selection-size"
app="$dir/SelectionSizeShowcase.app/Contents"
mkdir -p "$app/Resources" "$app/MacOS"
cp -R Resources/icon Resources/en.lproj Resources/zh-Hans.lproj "$app/Resources/"
# Offscreen allowlist only. No app entry point, controller, window or event host.
xcrun swiftc -swift-version 6 -parse-as-library \
    Sources/FinepinCore/{SelectionSize,ScreenshotFile}.swift \
    Sources/FinepinCore/{ShapeGesture,ShapeMarkup,ArrowGeometry,EllipseGeometry,StepAnnotation,StepBadge,StepLegend,FreehandGeometry,TextAnnotation,AnnotationHandoff,MosaicSource,EditorDocument}.swift \
    Sources/FinepinCore/ShotToolbarModel.swift Sources/ShotIcons.swift \
    Sources/SelectionSizeControl.swift Tests/Showcase/LakeScene.swift \
    Tests/Showcase/SelectionSizeShowcase.swift -o "$app/MacOS/SelectionSizeShowcase"
"$app/MacOS/SelectionSizeShowcase" "$dir"
