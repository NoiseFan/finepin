
import AppKit
import UniformTypeIdentifiers

@MainActor
final class RestoreSavePanel {
    static var cancellations = 0
    var title = ""
    var nameFieldStringValue = ""
    var allowedContentTypes: [UTType] = []
    var canCreateDirectories = false
    static var destination: URL?
    var url: URL? { Self.destination }
    func cancel(_ sender: Any?) {}
    func orderOut(_ sender: Any?) {}
    func begin(_ reply: (NSApplication.ModalResponse) -> Void) {
        RestoreSelectionSmoke.unexpected("window capture requested")
        reply(.cancel)
    }
    func beginSheetModal(for window: NSWindow, completionHandler: (NSApplication.ModalResponse) -> Void) {
        if url == nil { Self.cancellations += 1 }
        completionHandler(url == nil ? .cancel : .OK)
    }
}

// Compiled in the same file as RegionCaptureController by test-restore-selection.sh.
private extension RegionCaptureController {
    var fixtureOverlay: SelectionOverlayView? {
        guard panels.count == 1, let panel = panels.first, !panel.isVisible else { return nil }
        return panel.contentView as? SelectionOverlayView
    }

    var fixtureClosed: Bool {
        panels.isEmpty && savePanel == nil && snapshotTask == nil && windowCaptureTask == nil
    }
}

@main
@MainActor
struct RestoreSelectionSmoke {
    private struct Failure: Error, CustomStringConvertible {
        let description: String

        init(_ message: String = "required fixture control missing", file: String = #filePath, line: Int = #line) {
            description = "\(file):\(line) \(message)"
        }
    }

    // A synchronous AppKit callback cannot throw. Keep its first error until
    // the next throwing check or the host's final check after cleanup.
    private static var callbackFailure: Failure?

    static func unexpected(_ message: String, file: String = #filePath, line: Int = #line) {
        if callbackFailure == nil { callbackFailure = Failure(message, file: file, line: line) }
    }

    private static func check(_ condition: Bool, _ message: @autoclosure () -> String = "expected true, actual false",
                              file: String = #filePath, line: Int = #line) throws {
        if let callbackFailure { throw callbackFailure }
        if !condition { throw Failure(message(), file: file, line: line) }
    }

    private static func require<T>(_ value: T?, _ label: String, file: String = #filePath, line: Int = #line) throws -> T {
        guard let value else { throw Failure("missing \(label), actual nil", file: file, line: line) }
        return value
    }

    static let board = NSPasteboard.withUniqueName()
    static let pointer = CGPoint(x: 320, y: 240)
    static var buttons = 0
    static var failures = 0

    static func forbiddenWindows(_ options: CGWindowListOption, _ id: CGWindowID) -> CFArray? {
        unexpected("desktop window discovery requested, id=\(id)")
        return nil
    }

    static func dismissFailure(_ reply: (NSApplication.ModalResponse) -> Void) {
        failures += 1
        reply(.alertSecondButtonReturn)
    }

    static func key(_ code: UInt16, in view: SelectionOverlayView, modifiers: NSEvent.ModifierFlags = []) throws {
        let window = try require(view.window, "key target")
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                     timestamp: 0, windowNumber: window.windowNumber,
                                     context: nil, characters: "", charactersIgnoringModifiers: "",
                                     isARepeat: false, keyCode: code)
        view.keyDown(with: try require(event, "key event \(code)"))
    }

    static func drag(_ view: SelectionOverlayView, from start: CGPoint, to end: CGPoint, release: Bool = true) throws {
        let window = try require(view.window, "drag target")
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 1)
            return try require(event, "mouse event \(type) at \(point)")
        }
        view.mouseDown(with: try mouse(.leftMouseDown, start))
        view.mouseDragged(with: try mouse(.leftMouseDragged, end))
        if release { view.mouseUp(with: try mouse(.leftMouseUp, end)) }
    }

    static func click(_ identifier: String, in view: SelectionOverlayView) throws {
        guard let bar = view.subviews.compactMap({ $0 as? ShotToolbar }).first,
              let button = bar.subviews.compactMap({ $0 as? NSButton }).first(where: {
                  $0.accessibilityIdentifier() == identifier
              }), button.isEnabled else { throw Failure("button \(identifier) missing or disabled") }
        button.performClick(nil)
    }

    static func main() {
        do {
            try run()
            if let callbackFailure { throw callbackFailure }
        } catch {
            fputs("FAIL RestoreSelectionSmoke \(callbackFailure?.description ?? String(describing: error))\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    private static func run() throws {
        _ = NSApplication.shared
        let arguments = CommandLine.arguments.dropFirst()
        let folder = URL(fileURLWithPath: try require(arguments.first, "output directory"))
        let negative = arguments.dropFirst().first == "--negative-control"
        try check(!FileManager.default.fileExists(atPath: folder.path), "output path already exists: \(folder.path)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let controller = RegionCaptureController(outputDirectory: folder, regionClipboard: board)
        defer {
            controller.cleanupForTermination()
            board.releaseGlobally()
            if !controller.fixtureClosed { unexpected("overlay remained open after cleanup") }
            do {
                try FileManager.default.removeItem(at: folder)
                if negative {
                    print("RESTORE_CLEANUP closed=\(controller.fixtureClosed) releaseGlobally=called output=removed")
                }
            } catch {
                unexpected("output cleanup failed: \(error)")
                fputs("FAIL RestoreSelectionSmoke cleanup \(error)\n", stderr)
            }
        }
        func open(id: CGDirectDisplayID = 42, red: Bool = false) throws -> SelectionOverlayView {
            try check(controller.fixtureClosed)
            let space = try require(CGColorSpace(name: CGColorSpace.sRGB), "sRGB color space")
            let bitmap = CGContext(data: nil, width: 1280, height: 960, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            let context = try require(bitmap, "fixture bitmap")
            context.setFillColor(red: red ? 1 : 0, green: 0, blue: red ? 0 : 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 1280, height: 960))
            let frame = CGRect(x: 0, y: 0, width: 640, height: 480)
            let image = try require(context.makeImage(), "fixture image")
            controller.presentSelection(for: [.init(frame: frame, scale: 2, id: id, image: image)], regionOnly: true)
            let view = try require(controller.fixtureOverlay, "hidden overlay")
            try check(view.selection == nil && !view.showsRegionToolbar && view.window?.firstResponder === view)
            return view
        }
        func restore(_ expected: CGRect) throws -> SelectionOverlayView {
            let view = try open()
            try key(15, in: view)
            try check(view.selection == expected, "expected \(expected), actual \(String(describing: view.selection))")
            try check(view.showsRegionToolbar && view.canvas == nil)
            let pixels = CGRect(x: expected.minX * 2, y: (480 - expected.maxY) * 2,
                                width: expected.width * 2, height: expected.height * 2)
            try check(view.selectedPixels == pixels, "expected \(pixels), actual \(String(describing: view.selectedPixels))")
            return view
        }

        let first = try open()
        try key(15, in: first)
        try check(first.selection == nil)
        try drag(first, from: .init(x: 120, y: 80), to: .init(x: 260, y: 180))
        try key(53, in: first)
        let a = CGRect(x: 120, y: 80, width: 140, height: 100)
        let saved = try restore(a)
        try click("output.save", in: saved)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        try check(controller.fixtureClosed && files.count == 1 && files.first?.hasSuffix(".png") == true)

        let second = try open(red: true)
        let b = CGRect(x: 210, y: 150, width: 250, height: 160)
        try drag(second, from: b.origin, to: .init(x: b.maxX, y: b.maxY))
        try click("tool.rectangle", in: second)
        second.canvas?.document?.append(CGRect(x: 30, y: 40, width: 80, height: 45))
        try check(second.canvas?.document?.canUndo == true)
        try key(53, in: second)
        let replay = try restore(b)
        try key(36, in: replay)
        let png = try require(board.data(forType: .png), "private PNG")
        let decoded = try require(NSBitmapImageRep(data: png), "decoded PNG")
        try check(decoded.pixelsWide == 500 && decoded.pixelsHigh == 320,
                  "expected 500x320, actual \(decoded.pixelsWide)x\(decoded.pixelsHigh)")
        try check(decoded.bitsPerSample == 8 && decoded.samplesPerPixel == 4,
                  "expected 8-bit RGBA, actual \(decoded.bitsPerSample) bits, \(decoded.samplesPerPixel) channels")
        // Read raw samples. NSColor conversion via calibrated RGB alters exact values.
        var pixel = [Int](repeating: 0, count: 4)
        for y in 0..<decoded.pixelsHigh {
            for x in 0..<decoded.pixelsWide {
                decoded.getPixel(&pixel, atX: x, y: y)
                try check(pixel == [0, 0, 255, 255], "pixel (\(x), \(y)) expected [0, 0, 255, 255], actual \(pixel)")
            }
        }
        print("PASS first cancellation, saved A, cancelled B, R replay and current-frame PNG without old markup")

        let adjusted = try restore(b)
        if negative {
            // Fail with a live hidden overlay, a private PNG and a saved file.
            try check(adjusted.selection == nil, "negative control expected nil, actual \(String(describing: adjusted.selection))")
        }
        try drag(adjusted, from: pointer, to: .init(x: 340, y: 250))
        let moved = b.offsetBy(dx: 20, dy: 10)
        try check(adjusted.selection == moved)
        let edge = CGPoint(x: moved.maxX, y: moved.maxY)
        try drag(adjusted, from: edge, to: .init(x: edge.x + 20, y: edge.y + 10), release: false)
        try check(adjusted.selection != moved && adjusted.showsRegionToolbar && adjusted.selectedPixels != nil)
        try key(53, in: adjusted)
        try check(adjusted.selection == moved)
        try key(53, in: adjusted)
        let resized = try restore(moved)
        try drag(resized, from: edge, to: .init(x: edge.x + 20, y: edge.y + 10))
        try key(53, in: resized)
        let size = try restore(CGRect(x: moved.minX, y: moved.minY, width: 270, height: 170))
        guard let control = size.subviews.compactMap({ $0 as? SelectionSizeControl }).first,
              let width = control.subviews.compactMap({ $0 as? NSTextField }).first(where: {
                  $0.accessibilityIdentifier() == "selection.width"
              }) else { throw Failure(line: #line) }
        width.stringValue = "180"
        control.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: width))
        let c = CGRect(x: moved.minX, y: moved.minY, width: 180, height: 170)
        try check(size.selection == c)
        try key(1, in: size, modifiers: .command)
        try check(RestoreSavePanel.cancellations == 1 && size.selection == c && !controller.fixtureClosed)
        try check(try FileManager.default.contentsOfDirectory(atPath: folder.path) == files)
        try key(53, in: size)
        print("PASS restored move, live adjustment, Escape rollback, released resize, size commit and cancelled Save As")

        let preview = try restore(c)
        try drag(preview, from: c.origin, to: .init(x: 110, y: 125), release: false)
        try check(preview.adjustingSelection && preview.selection != c)
        controller.cleanupForTermination()
        let unfinished = try restore(c)
        try drag(unfinished, from: .init(x: 20, y: 20), to: .init(x: 112, y: 110), release: false)
        try check(unfinished.selection != c && !unfinished.showsRegionToolbar)
        try key(53, in: unfinished)
        let invalid = try open()
        try drag(invalid, from: .init(x: 22, y: 22), to: .init(x: 22, y: 140))
        try check(invalid.selection == nil)
        try key(53, in: invalid)
        let other = try open(id: 43)
        try key(15, in: other)
        try check(other.selection == nil)
        try key(53, in: other)
        let guarded = try open()
        buttons = 1
        try key(15, in: guarded)
        buttons = 0
        try key(15, in: guarded, modifiers: .shift)
        try check(guarded.selection == nil)
        try key(15, in: guarded)
        try check(guarded.selection == c)
        try key(53, in: guarded)
        print("PASS interrupted resize and drag, empty rectangle, display identity, mouse and modifier guards")

        let album = try require(arguments.dropFirst().first, "region album directory")
        try checkRegionMask(controller, album: URL(fileURLWithPath: album))
        try checkSteps(controller, folder: folder, album: URL(fileURLWithPath: album))
        try FileManager.default.removeItem(at: folder)
        try Data([42]).write(to: folder)
        let previousFailures = failures
        let failed = try open()
        try key(3, in: failed)
        try check(failed.selection == failed.bounds)
        try click("output.save", in: failed)
        try check(failures == previousFailures + 1 && controller.fixtureClosed)
        let full = try restore(failed.bounds)
        try key(53, in: full)
        let original = try Data(contentsOf: folder)
        try check(original == Data([42]) && controller.fixtureClosed)
        print("PASS full display, write failure, synthetic sheet cancellation and R replay")
    }
}
