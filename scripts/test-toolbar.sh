#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc -swift-version 6 \
    Sources/ShotIcons.swift Sources/ShotToolbar.swift Tests/ShotToolbarLayoutSmoke.swift \
    -framework AppKit -o .build/ShotToolbarLayoutSmoke
.build/ShotToolbarLayoutSmoke
