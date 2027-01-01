#!/bin/bash
set -euo pipefail
script_dir=$(cd "$(dirname "$0")" && pwd -P)
project_dir=$(cd "$script_dir/../.." && pwd -P)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/finepin-window-output-parity.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
cat > "$scratch/main.swift" <<'SWIFT'
import Foundation

do {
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
    let png = Data([1, 2, 3])
    guard WindowOutputParityCore.decideOutput(entries: []) == .wait,
          WindowOutputParityCore.decideOutput(entries: ["Finepin-1.png"]) == .ready("Finepin-1.png"),
          WindowOutputParityCore.decideOutput(entries: ["Finepin-1.png", "other.png"]) == .reject else {
        throw NSError(domain: "output-lifecycle", code: 6)
    }
    guard !WindowOutputParityCore.isCompletePNG(Data([1, 2, 3])),
          WindowOutputParityCore.canFinalizeIsolation(rootEntries: ["Desktop"], desktopEntries: []),
          !WindowOutputParityCore.canFinalizeIsolation(rootEntries: ["Desktop"], desktopEntries: ["late.png"]) else {
        throw NSError(domain: "output-lifecycle-negative", code: 7)
    }
    guard WindowOutputParityCore.acceptsActiveProcess(preview: true, candidateActive: true,
                                                      hostActive: false, hostIsActive: false),
          WindowOutputParityCore.acceptsActiveProcess(preview: true, candidateActive: false,
                                                      hostActive: true, hostIsActive: true),
          !WindowOutputParityCore.acceptsActiveProcess(preview: true, candidateActive: false,
                                                       hostActive: false, hostIsActive: true),
          WindowOutputParityCore.acceptsActiveProcess(preview: false, candidateActive: true,
                                                      hostActive: false, hostIsActive: true),
          !WindowOutputParityCore.acceptsActiveProcess(preview: false, candidateActive: false,
                                                       hostActive: true, hostIsActive: true) else {
        throw NSError(domain: "frontmost-routing", code: 8)
    }
    guard WindowOutputParityCore.acceptsClipboardGeneration(before: 7, after: 8, expected: png, actual: png) else {
        throw NSError(domain: "clipboard-positive", code: 3)
    }
    guard !WindowOutputParityCore.acceptsClipboardGeneration(before: 7, after: 9, expected: png, actual: png),
          !WindowOutputParityCore.acceptsClipboardGeneration(before: 7, after: 8, expected: png, actual: Data([9])) else {
        throw NSError(domain: "clipboard-negative", code: 4)
    }
    guard WindowOutputParityCore.matchesOwnedFile(expectedDevice: 1, expectedInode: 2, expectedData: png,
                                                  actualDevice: 1, actualInode: 2, actualData: png),
          !WindowOutputParityCore.matchesOwnedFile(expectedDevice: 1, expectedInode: 2, expectedData: png,
                                                   actualDevice: 1, actualInode: 3, actualData: png),
          !WindowOutputParityCore.matchesOwnedFile(expectedDevice: 1, expectedInode: 2, expectedData: png,
                                                   actualDevice: 1, actualInode: 2, actualData: Data([9])) else {
        throw NSError(domain: "ownership-negative", code: 5)
    }
    print("NEGATIVE_PASS clipboard-generation-and-ownership")
    print("POSITIVE_PASS equal-opaque-surfaces")
} catch {
    fputs("PURE_CHECK_FAILED \(error)\n", stderr)
    exit(1)
}
SWIFT
xcrun swiftc -swift-version 6 "$project_dir/E2E/WindowOutputParityCore.swift" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
