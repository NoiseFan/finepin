#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Compile the controller's actual failure, dismissal and cancellation paths
# against in-memory displays. The fixture supplies the set of surviving IDs.
build_root="${FINEPIN_BUILD_ROOT:-.build}"
mkdir -p "$build_root"
temp=$(mktemp -d "$build_root/window-sheet.XXXXXXXX")
trap 'rm -rf "$temp"' EXIT
source_file=Sources/RegionCaptureController.swift
members='isCurrentSession|acceptsSelectionInput|beginWindowPointer|moveWindowPointer|endWindowPointer|handleWindowAction|clearWindowSelectionState|updateWindowHighlights|refreshClosedWindows|finishWindowCapture|handleWindowCaptureFailure|restoreWindowPicker|clearSessionState'
{
    cat Tests/WindowSheetChecks.swift
    printf '\nprivate extension WindowSheetChecks {\n'
    sed -En "/^    private (func|var) ($members)[(:]/,/^    }$/p" "$source_file" |
        sed 's/CGWindowListCopyWindowInfo(\.optionOnScreenOnly, kCGNullWindowID)/windowListSnapshot/g'
    echo '}'
} > "$temp/Checks.swift"
sed -n '1,/^}/p' Sources/FinepinCore/ShapeGesture.swift > "$temp/RectangleHandle.swift"
inputs=(Sources/FinepinCore/{LastSelectionStore,RegionCaptureSession,SelectionSize,WindowSelection}.swift "$temp"/*.swift)
if grep -En 'import (AppKit|ScreenCaptureKit|ApplicationServices)|CGWindowListCopy|CGEvent|NSPasteboard|NSWorkspace|NSApplication|\.runModal\(' "${inputs[@]}"; then
    echo 'Unexpected desktop interface in window sheet checks.' >&2
    exit 1
fi
xcrun swiftc -swift-version 6 -parse-as-library -warnings-as-errors \
    -module-cache-path "${FINEPIN_MODULE_CACHE_PATH:-$temp/cache}" "${inputs[@]}" -o "$temp/checks"
"$temp/checks"
