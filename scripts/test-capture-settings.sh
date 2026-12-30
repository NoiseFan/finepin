#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

dir=".build/capture-settings"
mkdir -p "$dir"
temp=$(mktemp -d "$dir/test.XXXXXX")
trap 'rm -rf "$temp"' EXIT
app="$temp/CaptureSettingsTest.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp -R Resources/icon "$app/Resources/"
for lang in en zh-Hans; do
    mkdir -p "$app/Resources/$lang.lproj"
    cp "Resources/$lang.lproj/"{Localizable,CaptureSettings}.strings "$app/Resources/$lang.lproj/"
done

# Allow only the detached controls, their value types and drawing dependencies.
# Never link the app delegate, settings window, capture host or input adapters.
xcrun swiftc -swift-version 6 -parse-as-library \
    Sources/FinepinCore/{AnnotationHandoff,ArrowGeometry,EllipseGeometry,StepAnnotation,StepBadge,StepLegend,FreehandGeometry,EditorDocument,LivePin,MosaicSource,PinStreamOwner}.swift \
    Sources/FinepinCore/{ScreenshotFile,ScrollPolicy,ScrollPolicyMotion,ShapeGesture,ShapeMarkup,TextAnnotation}.swift \
    Sources/FinepinCore/{CaptureStylePreferences,ManualCapture,NumberDraft,ShotToolbarModel}.swift \
    Sources/{CaptureSettingsView,NumberInput,PinModeMenu,ShapeStyleControls,ShotIcons}.swift Tests/Showcase/CaptureSettingsTest.swift \
    -o "$app/MacOS/CaptureSettingsTest"

for lang in en zh-Hans; do
    suite=$(uuidgen)
    for phase in fresh reopen; do
        "$app/MacOS/CaptureSettingsTest" "$dir" "$lang" "$suite" "$phase" -AppleLanguages "($lang)"
    done
done
