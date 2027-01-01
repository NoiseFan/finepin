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

# Negative runs must fail through the same guard and teardown as the live panel.
for fault in owner cleanup; do
    log="$evidence_dir/injected-$fault.log"
    status=0
    "$scratch/panel-occlusion-smoke" "--fail-$fault" >"$log" 2>&1 || status=$?
    cat "$log"
    [[ "$status" == 1 ]]
    if [[ "$fault" == owner ]]; then
        grep -Fxq 'PANEL_SMOKE_CLEANUP verified=true reads=2' "$log"
        grep -Fxq 'PANEL_OCCLUSION_SMOKE FAIL injected-cg-owner' "$log"
    else
        grep -Fxq 'ORIGINAL_FAILURE injected-cg-owner' "$log"
        grep -Fxq 'CLEANUP_FAILED floating-panel cleanup-cg-unreadable' "$log"
        grep -Fxq 'PANEL_OCCLUSION_SMOKE FAIL cleanup-cg-unreadable' "$log"
    fi
    echo "EXPECTED_FAILURE fault=$fault status=$status verified=true"
done
