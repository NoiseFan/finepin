#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir="${1:-.build/long-image}"
mkdir -p "$dir"
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
app="$temp/LongImageAlbum.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp -R Resources/en.lproj Resources/icon "$app/Resources/"
# Only detached controls, generated lake scenes and editing primitives.
# Exclude the app, editor window, clipboard-backed canvas and capture hosts.
xcrun swiftc -swift-version 6 -parse-as-library \
    Sources/FinepinCore/{AnnotationHandoff,ArrowGeometry,EllipseGeometry,StepAnnotation,StepBadge,StepLegend,FreehandGeometry,EditorDocument,LongImageExport,LongImageScrollView}.swift \
    Sources/FinepinCore/{MosaicSource,ScreenshotFile,ShapeGesture,ShapeMarkup,ShotToolbarModel,TextAnnotation}.swift \
    Sources/{ShapeStyleControls,ShotIcons,ShotToolbar}.swift \
    Tests/Showcase/{LakeScene,LongImageAlbum}.swift -o "$app/MacOS/LongImageAlbum"
"$app/MacOS/LongImageAlbum" "$dir"
