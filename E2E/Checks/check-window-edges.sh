#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/finepin-window-edges.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT

# Isolate the real PNG decoder, error type and RGB channels from desktop code.
{
    echo 'import Foundation
import ImageIO
import UniformTypeIdentifiers'
    sed -n '/^enum RunnerError:/,/^}/p' E2E/FinepinE2E.swift
    echo 'enum RegionCopyFixture {'
    sed -n '/^    struct RGB {/,/let blue: UInt8/p' E2E/RegionCopyFixture.swift
    echo '}
}
@MainActor enum RegionSavePNGE2E {'
    sed -n '/^    static func decodePNG(/,/^    }/p' E2E/RegionSavePNGE2E.swift
    echo '}'
} > "$scratch/decoder.swift"
xcrun swiftc -swift-version 6 -warnings-as-errors -module-cache-path "$scratch/modules" \
    "$scratch/decoder.swift" E2E/WindowPNG.swift E2E/Checks/WindowEditorEdgesSmoke.swift -o "$scratch/edges"
"$scratch/edges"
