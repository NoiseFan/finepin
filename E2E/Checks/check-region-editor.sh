#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/finepin-region-editor.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT

# Compile only the in-memory PNG verifier, its error type and RGB channels.
# Neither the runner entry point nor the desktop fixtures belong in this test.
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
  sed -n '/^    static func verify(_ png:/,/^}/p' E2E/RegionSavePNGE2E.swift
} > "$scratch/pixels.swift"
xcrun swiftc -swift-version 6 -warnings-as-errors -module-cache-path "$scratch/modules" "$scratch/pixels.swift" E2E/Checks/RegionEditorPNGSmoke.swift -o "$scratch/editor-pixels"
"$scratch/editor-pixels"
