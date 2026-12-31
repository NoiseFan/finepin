#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -gt 1 || ( $# == 1 && "${1:-}" != --self-test ) ]]; then
    printf 'Usage: %s [--self-test]\n' "$0" >&2
    exit 2
fi

# Compile the real controller and overlay together. Only synthetic displays and
# private pasteboards enter this host. Never order a panel on screen or sample
# the user's mouse. Deliver Cancel directly to both save sheet callbacks.
if grep -nE 'precondition|fatalError|assert(ionFailure)?\(|[][:alnum:]_)}]!([^=]|$)|func main\(.*\)[^{]*throws' \
    Tests/RestoreSelectionSmoke.swift Tests/Showcase/{RegionMaskChecks,WindowMaskChecks,StepChecks}.swift; then
    echo 'Fixture checks must throw and clean up before exiting.' >&2
    exit 1
fi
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
        Sources/SystemCapturePicker.swift)
            sed -e '/^@MainActor private final class PickerProcess/,$d' \
                -e 's/launch: @escaping Launch = PickerProcess.launch/launch: @escaping Launch = { _, _ in throw CocoaError(.userCancelled) }/' \
                "$source" > "$temp/SystemCapturePicker.swift"
            ;;
        Sources/RegionCaptureController.swift)
            sed -e 's/panel.makeKeyAndOrderFront(nil)/_ = panel.makeFirstResponder(view)/' \
                -e '/^    private func hasScreenRecordingAccess(/,/^    }$/c\
    private func hasScreenRecordingAccess() -> Bool { RestoreSelectionSmoke.unexpected("unexpected capture entry"); return false }' \
                -e '/^    private func captureWindowImage(/,/^    }$/c\
    private func captureWindowImage(ids: Set<UInt32>, token: UUID) async -> WindowBitmap? { RestoreSelectionSmoke.unexpected("live window capture"); return nil }' \
                -e '/^    private func captureSnapshots(/,/^    }$/c\
    private func captureSnapshots(token: UUID) async { RestoreSelectionSmoke.unexpected("live display capture") }' \
                -e '/settings?.orderFront(nil)/d' -e '/settings?.makeKey()/d' \
                -e 's/let settings = self.originSettings/_ = self.originSettings/' \
                -e 's/let settings = originSettings/_ = originSettings/' \
                -e 's/NSWorkspace.shared.frontmostApplication/nil/g' \
                -e '/panel.makeKey()/d' \
                -e '/orderFrontRegardless()/d' \
                -e '/NSApp.activate(/d' \
                -e '/overlay.makeKey()/d' \
                -e 's/NSSavePanel/RestoreSavePanel/g' \
                -e 's/NSEvent.mouseLocation/RestoreSelectionSmoke.pointer/g' \
                -e 's/NSEvent.pressedMouseButtons/RestoreSelectionSmoke.buttons/g' \
                -e 's/CGWindowListCopyWindowInfo(/RestoreSelectionSmoke.forbiddenWindows(/g' \
                -e 's/alert.beginSheetModal(for: picker)/RestoreSelectionSmoke.dismissFailure/' \
                -e 's/alert.beginSheetModal(for: panel) { \[weak self, weak panel\] response in/RestoreSelectionSmoke.dismissFailure { [weak self, weak panel] response in/' \
                -e 's/NSPasteboard\.general/RestoreSelectionSmoke.board/g' \
                -e 's/regionClipboard: NSPasteboard = \.general/regionClipboard: NSPasteboard/' \
                "$source" > "$temp/RegionCaptureController.swift"
            # Give the fixture read access to this file's private panel array.
            printf '\n#sourceLocation(file: "Tests/RestoreSelectionSmoke.swift", line: 1)\n' >> "$temp/RegionCaptureController.swift"
            cat Tests/RestoreSelectionSmoke.swift >> "$temp/RegionCaptureController.swift"
            printf '\n#sourceLocation(file: "Tests/Showcase/RegionMaskChecks.swift", line: 1)\n' >> "$temp/RegionCaptureController.swift"
            cat Tests/Showcase/RegionMaskChecks.swift >> "$temp/RegionCaptureController.swift"
            printf '\n#sourceLocation(file: "Tests/Showcase/WindowMaskChecks.swift", line: 1)\n' >> "$temp/RegionCaptureController.swift"
            cat Tests/Showcase/WindowMaskChecks.swift >> "$temp/RegionCaptureController.swift"
            printf '\n#sourceLocation(file: "Tests/Showcase/StepChecks.swift", line: 1)\n' >> "$temp/RegionCaptureController.swift"
            cat Tests/Showcase/StepChecks.swift >> "$temp/RegionCaptureController.swift"
            ;;
        Sources/ScreenshotEditor.swift)
            # Preserve the first responder checks while replacing desktop activation
            # and system dialogs with a hidden window and controlled callbacks.
            sed -e '/NSApp.activate(/d' -e '/window.makeKeyAndOrderFront(/d' \
                -e 's/window.isVisible/!window.isVisible/g' \
                -e 's/window.isKeyWindow/!window.isVisible/g' -e 's/NSApp.isActive/!window.isVisible/g' \
                -e 's/NSSavePanel/RestoreSavePanel/g' \
                -e 's/alert.beginSheetModal(for: window) { \[weak self\] response in/RestoreSelectionSmoke.dismissFailure { [weak self] response in/' \
                "$source" > "$temp/ScreenshotEditor.swift"
            printf '\nextension ScreenshotEditor { var stepCanvas: EditorCanvas { canvas } }\n' >> "$temp/ScreenshotEditor.swift"
            ;;
        Sources/RegionSelectionOverlay.swift|Sources/EditorCanvas.swift|Sources/AnnotationTextView.swift)
            sed 's/NSPasteboard\.general/RestoreSelectionSmoke.board/g' "$source" > "$temp/${source##*/}"
            ;;
        *) sources+=("$source") ;;
    esac
done
if grep -Eq 'beginSheetModal\(for: picker|makeKeyAndOrderFront|orderFrontRegardless|\.orderFront\(|panel.makeKey\(|NSSavePanel|NSApp\.activate|NSWorkspace.shared.frontmostApplication|NSEvent\.(mouseLocation|pressedMouseButtons)|CGWindowListCopyWindowInfo|SCShareableContent|CGPreflightScreenCaptureAccess|/usr/sbin/screencapture|addGlobalMonitorForEvents|NSPasteboard\.general' "$temp"/*.swift; then
    printf 'Unexpected desktop interface in the fixture.\n' >&2
    exit 1
fi
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    Sources/FinepinCore/*.swift "${sources[@]}" "$temp"/*.swift -o "$app/MacOS/RestoreSelectionSmoke"
if [[ $# == 1 ]]; then
    status=0
    "$app/MacOS/RestoreSelectionSmoke" "$temp/rejected" --negative-control > "$temp/failure.log" 2>&1 || status=$?
    if [[ "$status" != 1 || -e "$temp/rejected" ]] ||
        ! grep -Eq '^FAIL RestoreSelectionSmoke Tests/RestoreSelectionSmoke.swift:[0-9]+ negative control expected nil, actual Optional\(' "$temp/failure.log" ||
        ! grep -Fxq 'RESTORE_CLEANUP closed=true releaseGlobally=called output=removed' "$temp/failure.log"; then
        cat "$temp/failure.log" >&2
        printf 'FAIL unexpected negative control result (exit %s)\n' "$status" >&2
        exit 1
    fi
    printf 'PASS negative control exited 1 with diagnostics, closed overlay, released private board and removed output\n'
fi
"$app/MacOS/RestoreSelectionSmoke" "$temp/output" "$temp/album"
test ! -e "$temp/output"
mkdir -p .build/region-mask
cp "$temp/album/"*.png .build/region-mask/
