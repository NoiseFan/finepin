#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Compile the real controller and overlay together. Only synthetic displays and
# private pasteboards enter this host. Never order a panel on screen or sample
# the user's mouse. Deliver Cancel directly to both save sheet callbacks.
mkdir -p .build
temp=$(mktemp -d .build/restore-test.XXXXXXXX)
trap 'rm -rf "$temp"' EXIT
app="$temp/RestoreSelectionSmoke.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cp -R Resources/{en.lproj,zh-Hans.lproj,icon} "$app/Resources/"
sources=()
for source in Sources/*.swift; do
    case "$source" in
        Sources/main.swift) continue ;;
        Sources/RegionCaptureController.swift)
            sed -e 's/panel.makeKeyAndOrderFront(nil)/_ = panel.makeFirstResponder(view)/' \
                -e '/orderFrontRegardless()/d' \
                -e '/NSApp.activate(/d' \
                -e '/overlay.makeKey()/d' \
                -e 's/NSSavePanel/RestoreSavePanel/g' \
                -e 's/NSEvent.mouseLocation/RestoreSelectionSmoke.pointer/g' \
                -e 's/NSEvent.pressedMouseButtons/RestoreSelectionSmoke.buttons/g' \
                -e 's/CGWindowListCopyWindowInfo(/RestoreSelectionSmoke.forbiddenWindows(/g' \
                -e 's/alert.beginSheetModal(for: panel) { \[weak self, weak panel\] response in/RestoreSelectionSmoke.dismissFailure { [weak self, weak panel] response in/' \
                -e 's/NSPasteboard\.general/RestoreSelectionSmoke.board/g' \
                -e 's/regionClipboard: NSPasteboard = \.general/regionClipboard: NSPasteboard/' \
                "$source" > "$temp/RegionCaptureController.swift"
            # Give the fixture read access to this file's private panel array.
            cat Tests/RestoreSelectionSmoke.swift >> "$temp/RegionCaptureController.swift"
            ;;
        Sources/RegionSelectionOverlay.swift|Sources/EditorCanvas.swift|Sources/AnnotationTextView.swift)
            sed 's/NSPasteboard\.general/RestoreSelectionSmoke.board/g' "$source" > "$temp/${source##*/}"
            ;;
        *) sources+=("$source") ;;
    esac
done
if grep -Eq 'makeKeyAndOrderFront|orderFrontRegardless|NSSavePanel|NSApp\.activate|NSEvent\.(mouseLocation|pressedMouseButtons)|CGWindowListCopyWindowInfo|NSPasteboard\.general' "$temp"/*.swift; then
    printf 'Unexpected desktop interface in the fixture.\n' >&2
    exit 1
fi
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    Sources/FinepinCore/*.swift "${sources[@]}" "$temp"/*.swift -o "$app/MacOS/RestoreSelectionSmoke"
"$app/MacOS/RestoreSelectionSmoke" "$temp/output"
