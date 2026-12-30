
import AppKit
import UniformTypeIdentifiers

@MainActor
private final class RestoreSavePanel {
    static var cancellations = 0
    var title = ""
    var nameFieldStringValue = ""
    var allowedContentTypes: [UTType] = []
    var canCreateDirectories = false
    var url: URL? { nil }
    func orderOut(_ sender: Any?) {}
    func begin(_ reply: (NSApplication.ModalResponse) -> Void) {
        preconditionFailure("Unexpected window capture")
    }
    func beginSheetModal(for window: NSWindow, completionHandler: (NSApplication.ModalResponse) -> Void) {
        Self.cancellations += 1
        completionHandler(.cancel)
    }
}

// Compiled in the same file as RegionCaptureController by test-restore-selection.sh.
private extension RegionCaptureController {
    var fixtureOverlay: SelectionOverlayView? {
        guard panels.count == 1, !panels[0].isVisible else { return nil }
        return panels[0].contentView as? SelectionOverlayView
    }

    var fixtureClosed: Bool { panels.isEmpty }
}

@main
@MainActor
struct RestoreSelectionSmoke {
    private struct Failure: Error { let line: Int }

    private static func check(_ condition: Bool, line: Int = #line) throws {
        guard condition else { throw Failure(line: line) }
    }

    static let board = NSPasteboard.withUniqueName()
    static let pointer = CGPoint(x: 320, y: 240)
    static var buttons = 0
    static var failures = 0

    static func forbiddenWindows(_ options: CGWindowListOption, _ id: CGWindowID) -> CFArray? {
        preconditionFailure("Desktop window discovery is forbidden")
    }

    static func dismissFailure(_ reply: (NSApplication.ModalResponse) -> Void) {
        failures += 1
        reply(.alertSecondButtonReturn)
    }

    static func key(_ code: UInt16, in view: SelectionOverlayView, modifiers: NSEvent.ModifierFlags = []) {
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                            timestamp: 0, windowNumber: view.window!.windowNumber,
                                            context: nil, characters: "", charactersIgnoringModifiers: "",
                                            isARepeat: false, keyCode: code)!)
    }

    static func drag(_ view: SelectionOverlayView, from start: CGPoint, to end: CGPoint, release: Bool = true) {
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                               windowNumber: view.window!.windowNumber, context: nil,
                               eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: mouse(.leftMouseDown, start))
        view.mouseDragged(with: mouse(.leftMouseDragged, end))
        if release { view.mouseUp(with: mouse(.leftMouseUp, end)) }
    }

    static func click(_ identifier: String, in view: SelectionOverlayView) throws {
        guard let bar = view.subviews.compactMap({ $0 as? ShotToolbar }).first,
              let button = bar.subviews.compactMap({ $0 as? NSButton }).first(where: {
                  $0.accessibilityIdentifier() == identifier
              }), button.isEnabled else { throw Failure(line: #line) }
        button.performClick(nil)
    }

    static func main() throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let controller = RegionCaptureController(outputDirectory: folder, regionClipboard: board)
        defer {
            controller.cleanupForTermination()
            board.releaseGlobally()
        }
        func open(id: CGDirectDisplayID = 42, red: Bool = false) throws -> SelectionOverlayView {
            try check(controller.fixtureClosed)
            let context = CGContext(data: nil, width: 1280, height: 960, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(red: red ? 1 : 0, green: 0, blue: red ? 0 : 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 1280, height: 960))
            let frame = CGRect(x: 0, y: 0, width: 640, height: 480)
            controller.presentSelection(for: [.init(frame: frame, scale: 2, id: id, image: context.makeImage()!)],
                                        regionOnly: true)
            guard let view = controller.fixtureOverlay else { throw Failure(line: #line) }
            try check(view.selection == nil && !view.showsRegionToolbar && view.window?.firstResponder === view)
            return view
        }
        func restore(_ expected: CGRect) throws -> SelectionOverlayView {
            let view = try open()
            key(15, in: view)
            try check(view.selection == expected && view.showsRegionToolbar && view.canvas == nil)
            try check(view.selectedPixels == CGRect(x: expected.minX * 2, y: (480 - expected.maxY) * 2,
                                                       width: expected.width * 2, height: expected.height * 2))
            return view
        }

        let first = try open()
        key(15, in: first)
        try check(first.selection == nil)
        drag(first, from: .init(x: 120, y: 80), to: .init(x: 260, y: 180))
        key(53, in: first)
        let a = CGRect(x: 120, y: 80, width: 140, height: 100)
        let saved = try restore(a)
        try click("output.save", in: saved)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        try check(controller.fixtureClosed && files.count == 1 && files[0].hasSuffix(".png"))

        let second = try open(red: true)
        let b = CGRect(x: 210, y: 150, width: 250, height: 160)
        drag(second, from: b.origin, to: .init(x: b.maxX, y: b.maxY))
        try click("tool.rectangle", in: second)
        second.canvas?.document?.append(CGRect(x: 30, y: 40, width: 80, height: 45))
        try check(second.canvas?.document?.canUndo == true)
        key(53, in: second)
        let replay = try restore(b)
        key(36, in: replay)
        guard let png = board.data(forType: .png), let decoded = NSBitmapImageRep(data: png) else {
            throw Failure(line: #line)
        }
        try check(decoded.pixelsWide == 500 && decoded.pixelsHigh == 320)
        try check(decoded.bitsPerSample == 8 && decoded.samplesPerPixel == 4)
        // Read raw samples. NSColor conversion via calibrated RGB alters exact values.
        var pixel = [Int](repeating: 0, count: 4)
        for y in 0..<decoded.pixelsHigh {
            for x in 0..<decoded.pixelsWide {
                decoded.getPixel(&pixel, atX: x, y: y)
                try check(pixel == [0, 0, 255, 255])
            }
        }
        print("PASS first cancellation, saved A, cancelled B, R replay and current-frame PNG without old markup")

        let adjusted = try restore(b)
        drag(adjusted, from: pointer, to: .init(x: 340, y: 250))
        let moved = b.offsetBy(dx: 20, dy: 10)
        try check(adjusted.selection == moved)
        let edge = CGPoint(x: moved.maxX, y: moved.maxY)
        drag(adjusted, from: edge, to: .init(x: edge.x + 20, y: edge.y + 10), release: false)
        try check(adjusted.selection != moved && adjusted.showsRegionToolbar && adjusted.selectedPixels != nil)
        key(53, in: adjusted)
        try check(adjusted.selection == moved)
        key(53, in: adjusted)
        let resized = try restore(moved)
        drag(resized, from: edge, to: .init(x: edge.x + 20, y: edge.y + 10))
        key(53, in: resized)
        let size = try restore(CGRect(x: moved.minX, y: moved.minY, width: 270, height: 170))
        guard let control = size.subviews.compactMap({ $0 as? SelectionSizeControl }).first,
              let width = control.subviews.compactMap({ $0 as? NSTextField }).first(where: {
                  $0.accessibilityIdentifier() == "selection.width"
              }) else { throw Failure(line: #line) }
        width.stringValue = "180"
        control.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: width))
        let c = CGRect(x: moved.minX, y: moved.minY, width: 180, height: 170)
        try check(size.selection == c)
        key(1, in: size, modifiers: .command)
        try check(RestoreSavePanel.cancellations == 1 && size.selection == c && !controller.fixtureClosed)
        try check(try FileManager.default.contentsOfDirectory(atPath: folder.path) == files)
        key(53, in: size)
        print("PASS restored move, live adjustment, Escape rollback, released resize, size commit and cancelled Save As")

        let preview = try restore(c)
        drag(preview, from: c.origin, to: .init(x: 110, y: 125), release: false)
        try check(preview.adjustingSelection && preview.selection != c)
        controller.cleanupForTermination()
        let unfinished = try restore(c)
        drag(unfinished, from: .init(x: 20, y: 20), to: .init(x: 112, y: 110), release: false)
        try check(unfinished.selection != c && !unfinished.showsRegionToolbar)
        key(53, in: unfinished)
        let invalid = try open()
        drag(invalid, from: .init(x: 22, y: 22), to: .init(x: 22, y: 140))
        try check(invalid.selection == nil)
        key(53, in: invalid)
        let other = try open(id: 43)
        key(15, in: other)
        try check(other.selection == nil)
        key(53, in: other)
        let guarded = try open()
        buttons = 1
        key(15, in: guarded)
        buttons = 0
        key(15, in: guarded, modifiers: .shift)
        try check(guarded.selection == nil)
        key(15, in: guarded)
        try check(guarded.selection == c)
        key(53, in: guarded)
        print("PASS interrupted resize and drag, empty rectangle, display identity, mouse and modifier guards")

        try FileManager.default.removeItem(at: folder)
        try Data([42]).write(to: folder)
        let failed = try open()
        key(3, in: failed)
        try check(failed.selection == failed.bounds)
        try click("output.save", in: failed)
        try check(failures == 1 && controller.fixtureClosed)
        let full = try restore(failed.bounds)
        key(53, in: full)
        let original = try Data(contentsOf: folder)
        try check(original == Data([42]) && controller.fixtureClosed)
        print("PASS full display, write failure, synthetic sheet cancellation and R replay")
    }
}
