#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Drive the capture controller from synthetic displays. Substitute window
# capture, save sheets, editor focus, failure responses and clipboard writes.
# Leave all AppKit panels hidden, using no desktop discovery or system input.
if [[ $# -gt 1 || ( $# == 1 && "${1:-}" != --typecheck ) ]]; then
    echo 'Usage: scripts/test-window-host.sh [--typecheck]' >&2
    exit 2
fi
if grep -nE 'precondition|fatalError|assert(ionFailure)?\(|[][:alnum:]_)}]!([^=]|$)|func main\(.*\)[^{]*throws' \
    Tests/WindowActionsHost.swift Tests/ManualCaptureSmoke.swift Tests/Showcase/{WindowFixture,RegionHighlightChecks}.swift; then
    echo 'Failed fixture expectations must throw and unwind before exiting.' >&2
    exit 1
fi
mkdir -p .build
temp=$(mktemp -d .build/window-host.XXXXXXXX)
trap 'rm -rf "$temp"' EXIT
app="$temp/WindowActionsHost.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources" "$temp/album"
cp -R Resources/{en.lproj,zh-Hans.lproj,icon} "$app/Resources/"
sources=(Tests/Showcase/{WindowFixture,RegionHighlightChecks}.swift)
for source in Sources/*.swift; do
    case "$source" in
        Sources/main.swift|Sources/ScreenshotEditor.swift) continue ;;
        Sources/CaptureSettingsWindow.swift)
            sed -e '/NSApp.activate(/d' -e '/window.makeKeyAndOrderFront(/d' -e '/window.deminiaturize(/d' \
                "$source" > "$temp/CaptureSettingsWindow.swift"
            echo 'extension CaptureSettingsWindow { var entryFixtureWindow: NSWindow { window } }' >> "$temp/CaptureSettingsWindow.swift"
            ;;
        Sources/SystemCapturePicker.swift)
            sed -e '/^@MainActor private final class PickerProcess/,$d' \
                -e 's/launch: @escaping Launch = PickerProcess.launch/launch: @escaping Launch = { _, _ in throw WindowFixtureFailure("unexpected system picker") }/' \
                -e '/^    static func at(/,/^    }$/c\
    static func at(_ point: CGPoint) -> Self? { CaptureEntryChecks.pointer }' \
                "$source" > "$temp/SystemCapturePicker.swift"
            ;;
        Sources/RegionCaptureController.swift)
            sed -e '/^    private func captureWindowImage(/,/^    }$/c\
    private func captureWindowImage(ids: Set<UInt32>, token: UUID) async -> WindowBitmap? {\
        WindowActionsHost.ids = ids\
        return WindowActionsHost.image.map { WindowBitmap(image: $0, outputScale: 2) }\
    }' \
                -e '/^    private func captureSnapshots(/,/^    }$/c\
    private func captureSnapshots(token: UUID) async { do { try supplySnapshots(token: token) } catch { WindowActionsHost.unexpected("missing snapshot") } }' \
                -e '/^    private func hasScreenRecordingAccess(/,/^    }$/c\
    private func hasScreenRecordingAccess() -> Bool { CaptureEntryChecks.allowed }' \
                -e '/^    private func showCaptureFailure(/,/^    }$/c\
    private func showCaptureFailure() { CaptureEntryChecks.errors += 1 }' \
                -e '/^    private func refreshClosedWindows(/,/^    }$/c\
    private func refreshClosedWindows() -> Bool { true }' \
                -e '/^    private func makeWindowSelectionController(/,/^    }$/c\
    private func makeWindowSelectionController() { windowSelectionController = FinepinWindowSelectionController(targets: FinepinWindowTargets(frontToBack: [])) }' \
                -e 's/board.writeObjects(items)/WindowActionsHost.write(items)/' \
                -e 's/if let settings, settings.isVisible/if let settings, CaptureEntryChecks.settingsVisible/' \
                -e 's/settings.orderOut(nil)/CaptureEntryChecks.settingsVisible = false/' \
                -e 's/settings?.orderFront(nil)/if let settings { CaptureEntryChecks.restore(settings) }/' \
                -e '/settings?.makeKey()/d' \
                -e '/panel.makeKey()/d' \
                -e 's/alert.runModal()/WindowActionsHost.forbiddenAlert()/g' \
                -e 's/alert.beginSheetModal(for: picker)/WindowActionsHost.dismissFailure/' \
                -e 's/NSWorkspace.shared.frontmostApplication/nil/g' \
                -e 's/panel.makeKeyAndOrderFront(nil)/_ = panel.makeFirstResponder(view)/' \
                -e '/orderFrontRegardless()/d' \
                -e '/NSApp.activate(/d' \
                -e '/overlay.makeKey()/d' \
                -e 's/NSSavePanel/WindowSavePanel/g' \
                -e 's/NSEvent.mouseLocation/WindowActionsHost.pointer/g' \
                -e 's/NSEvent.pressedMouseButtons/WindowActionsHost.buttons/g' \
                -e 's/CGWindowListCopyWindowInfo(/WindowActionsHost.forbiddenWindows(/g' \
                -e 's/alert.beginSheetModal(for: panel) { \[weak self, weak panel\] response in/WindowActionsHost.dismissFailure { [weak self, weak panel] response in/' \
                -e 's/alert.beginSheetModal(for: panel)$/WindowActionsHost.editorFailure()/' \
                -e 's/NSPasteboard\.general/WindowActionsHost.board/g' \
                -e 's/regionClipboard: NSPasteboard = \.general/regionClipboard: NSPasteboard/' \
                "$source" > "$temp/RegionCaptureController.swift"
            printf '\n#sourceLocation(file: "Tests/WindowActionsHost.swift", line: 1)\n' >> "$temp/RegionCaptureController.swift"
            cat Tests/WindowActionsHost.swift >> "$temp/RegionCaptureController.swift"
            printf '\n#sourceLocation(file: "Tests/ManualCaptureSmoke.swift", line: 1)\n' >> "$temp/RegionCaptureController.swift"
            cat Tests/ManualCaptureSmoke.swift >> "$temp/RegionCaptureController.swift"
            ;;
        Sources/RegionSelectionOverlay.swift|Sources/EditorCanvas.swift|Sources/AnnotationTextView.swift)
            sed 's/NSPasteboard\.general/WindowActionsHost.board/g' "$source" > "$temp/${source##*/}"
            ;;
        *) sources+=("$source") ;;
    esac
done
if grep -Eq 'beginSheetModal\(for: picker|makeKeyAndOrderFront|panel.makeKey\(|orderFrontRegardless|NSSavePanel|NSApp\.activate|NSEvent\.(mouseLocation|pressedMouseButtons)|CGWindowListCopyWindowInfo|NSPasteboard\.general|SCShareableContent|\.orderFront\(|CGPreflightScreenCaptureAccess|/usr/sbin/screencapture|addGlobalMonitorForEvents|alert\.runModal|WindowActionsShowcase' "$temp"/*.swift; then
    echo 'Unexpected desktop interface in the fixture.' >&2
    exit 1
fi
inputs=(Sources/FinepinCore/*.swift "${sources[@]}" "$temp"/*.swift)
if [[ $# == 1 ]]; then
    for arch in arm64 x86_64; do
        xcrun swiftc -swift-version 6 -target "$arch-apple-macosx13.0" -parse-as-library \
            -warnings-as-errors -typecheck "${inputs[@]}"
        echo "PASS $arch typecheck"
    done
    exit 0
fi
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macosx13.0" -parse-as-library \
    -warnings-as-errors "${inputs[@]}" -o "$app/MacOS/WindowActionsHost"
"$app/MacOS/WindowActionsHost" "$temp/output" "$temp/album"
test ! -e "$temp/output"
mkdir -p .build/window-actions-host
cp "$temp/album/"*.png .build/window-actions-host/
