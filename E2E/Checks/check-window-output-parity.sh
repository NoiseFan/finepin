#!/bin/bash
set -euo pipefail
script_dir=$(cd "$(dirname "$0")" && pwd -P)
project_dir=$(cd "$script_dir/../.." && pwd -P)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/finepin-window-output-parity.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
cat > "$scratch/main.swift" <<'SWIFT'
import Foundation

let opaque = try WindowOutputPixelSurface(width: 2, height: 1,
    rgba: [255, 0, 0, 255, 0, 255, 0, 255])
try WindowOutputParityCore.compare([opaque, opaque])
let mismatch = try WindowOutputPixelSurface(width: 2, height: 1,
    rgba: [255, 0, 0, 255, 0, 0, 255, 255])
do {
    try WindowOutputParityCore.compare([opaque, mismatch])
    throw NSError(domain: "expected-failure", code: 1)
} catch let error as WindowOutputParityError {
    guard case .pixelMismatch = error else { throw error }
    print("NEGATIVE_PASS pixel-mismatch")
}
let translucent = try WindowOutputPixelSurface(width: 1, height: 1,
    rgba: [255, 255, 255, 254])
do {
    try WindowOutputParityCore.compare([opaque, translucent])
    throw NSError(domain: "expected-failure", code: 2)
} catch let error as WindowOutputParityError {
    guard case .nonOpaque = error else { throw error }
    print("NEGATIVE_PASS alpha")
}
print("POSITIVE_PASS equal-opaque-surfaces")
SWIFT
xcrun swiftc -swift-version 6 "$project_dir/E2E/WindowOutputParityCore.swift" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
