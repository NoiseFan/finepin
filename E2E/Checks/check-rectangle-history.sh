#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/finepin-rectangle.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT

# Keep the pure checks independent of AppKit, input, capture and the runner entry point.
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
} > "$scratch/types.swift"
xcrun swiftc -swift-version 6 -warnings-as-errors -module-cache-path "$scratch/modules" \
    "$scratch/types.swift" E2E/RectanglePixels.swift E2E/Checks/RectangleHistorySmoke.swift -o "$scratch/check"
"$scratch/check" "$@"
