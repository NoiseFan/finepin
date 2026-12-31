#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
temp=$(mktemp -d .build/selection-size-input.XXXXXXXX)
trap 'rm -rf "$temp"' EXIT
xcrun swiftc -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macosx13.0" \
    Sources/FinepinCore/*.swift Sources/{ShotIcons,SelectionSizeControl}.swift \
    Tests/Showcase/SelectionSizeInputTest.swift -o "$temp/SelectionSizeInputTest"
"$temp/SelectionSizeInputTest"
