#!/bin/bash
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd -P)
cd "$script_dir/.."
mkdir -p .build
xcrun swiftc -swift-version 6 \
    Sources/FinepinCore/ShotToolbarModel.swift Sources/ShotIcons.swift Sources/ShotToolbar.swift \
    Tests/ShotToolbarLayoutSmoke.swift -framework AppKit -o .build/ShotToolbarLayoutSmoke
.build/ShotToolbarLayoutSmoke
test "$(find Resources/icon -maxdepth 1 -type f -name '*.svg' | wc -l | tr -d ' ')" -eq 22
echo "SHOT_TOOLBAR_RESOURCE_PASS count=22"
