#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/finepin-window-panel.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
evidence_dir=${DRUM7_EVIDENCE_DIR:?set DRUM7_EVIDENCE_DIR to the evidence directory}
mkdir -p "$evidence_dir"
xcrun swiftc -swift-version 6 -warnings-as-errors -module-cache-path "$scratch/modules" \
    -framework AppKit -framework ScreenCaptureKit \
    Sources/FinepinCore/*.swift E2E/WindowPanelOcclusionEvidence.swift \
    E2E/Checks/WindowPanelOcclusionSmoke.swift -o "$scratch/panel-occlusion-smoke" \
    | tee "$evidence_dir/window-panel-occlusion-compile.txt"
"$scratch/panel-occlusion-smoke" | tee "$evidence_dir/window-panel-occlusion-smoke.txt"
