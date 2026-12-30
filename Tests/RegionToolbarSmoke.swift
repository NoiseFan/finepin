import AppKit
import UniformTypeIdentifiers

/// Exercise the production views and controller from an already frozen image.
/// No screen capture, system input injection or general pasteboard access.
@main
@MainActor
struct RegionToolbarSmoke {
    static let colors = [
        NSColor(srgbRed: 0.9, green: 0.2, blue: 0.3, alpha: 1),
        NSColor(srgbRed: 0.1, green: 0.7, blue: 0.4, alpha: 1),
        NSColor(srgbRed: 0.1, green: 0.4, blue: 0.9, alpha: 1),
        NSColor(srgbRed: 0.9, green: 0.7, blue: 0.1, alpha: 1)
    ]

    static func main() {
        do { try run() } catch {
            fputs("FAIL \(error)\n", stderr)
            exit(1)
        }
    }

    static func run() throws {
        let previous = NSWorkspace.shared.frontmostApplication
        defer { previous?.activate() }
        let app = NSApplication.shared
        let interactive = ProcessInfo.processInfo.environment["FINEPIN_CONFIRM_SAVE_AS"] == "1"
        let editorInteractive = ProcessInfo.processInfo.environment["FINEPIN_CONFIRM_EDITOR"] == "1"
        let rectangleInteractive = ProcessInfo.processInfo.environment["FINEPIN_CONFIRM_RECTANGLE"] == "1"
        let arrowInteractive = ProcessInfo.processInfo.environment["FINEPIN_CONFIRM_ARROW"] == "1"
        let textInteractive = ProcessInfo.processInfo.environment["FINEPIN_CONFIRM_TEXT"] == "1"
        let mosaicInteractive = ProcessInfo.processInfo.environment["FINEPIN_CONFIRM_MOSAIC"] == "1"
        let pinInteractive = ProcessInfo.processInfo.environment["FINEPIN_CONFIRM_PIN"] == "1"
        app.setActivationPolicy(pinInteractive || mosaicInteractive || interactive || editorInteractive || rectangleInteractive || arrowInteractive || textInteractive ? .regular : .accessory)
        app.finishLaunching()

        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = RegionCaptureController(outputDirectory: folder, regionClipboard: board)
        defer { controller.cleanupForTermination() }
        try exercisePins(controller, board: board, folder: folder, interactive: pinInteractive)
        try exerciseMosaic(controller, board: board, folder: folder, interactive: mosaicInteractive)
        try exerciseText(controller, board: board, folder: folder, interactive: textInteractive)
        let originalCount = board.changeCount
        let first = try selectedOverlay(controller)
        let originalRect = first.selection
        let buttons = try controls(first)
        if let path = ProcessInfo.processInfo.environment["FINEPIN_TOOLBAR_PREVIEW"] {
            let rep = first.bitmapImageRepForCachingDisplay(in: first.bounds)!
            first.cacheDisplay(in: first.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        }
        buttons[3].performClick(nil)
        let sheet = try saveSheet()
        // Stale or simultaneous button presses cannot publish while the panel owns input.
        buttons[0].performClick(nil)
        buttons[1].performClick(nil)
        buttons[2].performClick(nil)
        buttons[4].performClick(nil)
        precondition(sheet.isVisible && first.window?.isVisible == true && board.changeCount == originalCount)
        sheet.cancel(nil)
        try wait("cancel Save As") { !sheet.isVisible && first.window?.firstResponder === first }
        precondition(first.selection == originalRect && first.showsRegionToolbar)
        let cancelled = try files(in: folder)
        precondition(cancelled.isEmpty)
        print("PASS save-as-cancel preserved selection and keyboard focus")

        buttons[2].performClick(nil)
        let saved = try files(in: folder).filter { $0.lastPathComponent.hasPrefix("Finepin-") }
        precondition(saved.count == 1 && first.window?.isVisible != true)
        let chosen = saved[0]
        let expected = try Data(contentsOf: chosen)
        try checkPNG(expected)
        print("PASS direct save used folder and exact crop")

        if interactive {
            let second = try selectedOverlay(controller)
            try controls(second)[3].performClick(nil)
            _ = try saveSheet()
            let destination = folder.appendingPathComponent("Chosen.png")
            fputs("Use Shift-Cmd-G to open \(folder.path), then save Chosen.png within 90 seconds.\n", stderr)
            try wait("save file", timeout: 90) {
                second.window?.isVisible != true && FileManager.default.fileExists(atPath: destination.path)
            }
            let result = try Data(contentsOf: destination)
            precondition(result == expected)
            print("PASS save-as saved chosen PNG")
        }

        let third = try selectedOverlay(controller)
        // Retained controls from a completed session must not target this one.
        buttons[4].performClick(nil)
        precondition(third.window?.isVisible == true && board.changeCount == originalCount)
        try controls(third)[0].performClick(nil)
        let count = try files(in: folder).count
        precondition(third.window?.isVisible != true && count == (interactive ? 2 : 1) && board.changeCount == originalCount)
        print("PASS cancel and save left clipboard unchanged")

        for round in 1...2 {
            let view = try selectedOverlay(controller, reversed: round == 2)
            let png = try freshCopy(on: board, from: view.window) {
                try controls(view)[4].performClick(nil)
            }
            try checkPNG(png, reversed: round == 2)
            print("PASS copy round=\(round)")
        }
        let badFolder = RegionCaptureController(outputDirectory: chosen, regionClipboard: board)
        defer { badFolder.cleanupForTermination() }
        let failed = try selectedOverlay(badFolder)
        try controls(failed)[2].performClick(nil)
        try wait("failure alert") { failed.window?.attachedSheet?.isVisible == true }
        precondition(failed.selection == originalRect && failed.showsRegionToolbar)
        failed.window?.attachedSheet?.defaultButtonCell?.performClick(nil)
        let retry = try saveSheet()
        retry.cancel(nil)
        try wait("retry panel cancellation") { !retry.isVisible && failed.window?.firstResponder === failed }
        precondition(failed.selection == originalRect && failed.showsRegionToolbar)
        try controls(failed)[0].performClick(nil)
        let unchanged = try Data(contentsOf: chosen)
        precondition(unchanged == expected)
        print("PASS failed save retained crop, offered Save As and preserved existing file")
        try exerciseEditor(controller, board: board, folder: folder, badFolder: badFolder, interactive: editorInteractive)
        try exerciseRectangle(controller, board: board, folder: folder, interactive: rectangleInteractive)
        try exerciseArrow(controller, board: board, folder: folder, interactive: arrowInteractive)
    }

    static func selectedOverlay(_ controller: RegionCaptureController, reversed: Bool = false, select: Bool = true,
                                fixture: CGImage? = nil) throws -> SelectionOverlayView {
        guard let screen = NSScreen.main else { throw Failure("no desktop session") }
        let size = CGSize(width: 640, height: 420)
        let frame = CGRect(x: screen.visibleFrame.midX - 320, y: screen.visibleFrame.midY - 210,
                           width: size.width, height: size.height)
        let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for i in 0..<4 {
            context.setFillColor(colors[reversed ? 3 - i : i].cgColor)
            context.fill(CGRect(x: i % 2 * 320, y: i < 2 ? 210 : 0, width: 320, height: 210))
        }
        controller.presentSelection(for: [.init(frame: frame, scale: 1, id: CGMainDisplayID(), image: fixture ?? context.makeImage()!)])
        guard let panel = NSApp.windows.compactMap({ $0 as? SelectionOverlayPanel }).first(where: { $0.isVisible }),
              let view = panel.contentView as? SelectionOverlayView else { throw Failure("selection panel missing") }
        if !select { return view }
        func mouse(_ kind: NSEvent.EventType, x: Int, y: Int) -> NSEvent {
            NSEvent.mouseEvent(with: kind, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                              windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: mouse(.leftMouseDown, x: 192, y: 138))
        view.mouseDragged(with: mouse(.leftMouseDragged, x: 448, y: 282))
        precondition(!view.showsRegionToolbar)
        view.mouseUp(with: mouse(.leftMouseUp, x: 448, y: 282))
        view.layoutSubtreeIfNeeded()
        precondition(view.showsRegionToolbar)
        return view
    }

    static func controls(_ view: SelectionOverlayView) throws -> [NSButton] {
        guard let toolbar = view.subviews.compactMap({ $0 as? ShotToolbar }).first,
              !toolbar.isHidden, view.bounds.contains(toolbar.frame) else { throw Failure("toolbar missing or clipped") }
        let controls = toolbar.subviews.compactMap { $0 as? NSButton }
        precondition(controls.map { $0.accessibilityIdentifier() } == ["tool.rectangle", "tool.circle", "tool.line", "tool.arrow", "tool.pen", "tool.highlighter", "tool.mosaic", "tool.regionHighlight", "tool.text", "tool.number", "undo", "redo", "cancel", "output.editor", "output.save", "output.saveAs", "output.copy"])
        let label = String(localized: "toolbar.tool.rectangle")
        precondition(label != "toolbar.tool.rectangle" && controls.first?.accessibilityLabel() == label)
        for name in ["line", "arrow", "pen", "highlighter"] {
            let key = "toolbar.tool." + name
            let label = String(localized: .init(key))
            guard label != key, controls.first(where: { $0.accessibilityIdentifier() == "tool." + name })?.accessibilityLabel() == label
            else { throw Failure("missing localized " + name + " button") }
        }
        let buttons = Array(controls.drop(while: { $0.accessibilityIdentifier() != "cancel" }))
        let gap = view.convert(CGPoint(x: buttons[0].frame.minX - 3, y: toolbar.bounds.midY), from: toolbar)
        precondition(view.hitTest(gap) === toolbar)
        for button in buttons {
            let point = view.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)
            precondition(view.hitTest(point) === button && button.isEnabled)
        }
        return buttons
    }

    static func checkPNG(_ png: Data, reversed: Bool = false) throws {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == 256, image.height == 144 else { throw Failure("unexpected PNG") }
        let bitmap = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                               bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = bitmap.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<144 {
            for x in 0..<256 {
                let i = (y < 72 ? 0 : 2) + (x < 128 ? 0 : 1)
                let expected = colors[reversed ? 3 - i : i]
                let offset = (y * image.width + x) * 4
                guard abs(CGFloat(bytes[offset]) - expected.redComponent * 255) <= 1,
                      abs(CGFloat(bytes[offset + 1]) - expected.greenComponent * 255) <= 1,
                      abs(CGFloat(bytes[offset + 2]) - expected.blueComponent * 255) <= 1,
                      bytes[offset + 3] == 255 else { throw Failure("unexpected pixel at (\(x), \(y))") }
            }
        }
    }

    static func freshCopy(on board: NSPasteboard, from window: NSWindow?,
                          perform: () throws -> Void) throws -> Data {
        guard let window, window.isVisible else { throw Failure("missing source window before copy") }
        let sentinel = UUID().uuidString
        board.clearContents()
        guard board.setString(sentinel, forType: .string),
              board.string(forType: .string) == sentinel, board.data(forType: .png) == nil else {
            throw Failure("could not seed a fresh clipboard sentinel")
        }
        let before = board.changeCount
        try perform()
        guard board.changeCount > before, board.string(forType: .string) == nil,
              let png = board.data(forType: .png), !png.isEmpty else {
            throw Failure("missing fresh PNG after copy")
        }
        guard !window.isVisible else { throw Failure("source window did not close after copy") }
        print("PASS fresh PNG changeCount=\(before)->\(board.changeCount), source closed")
        return png
    }

    static func files(in folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    }

    static func saveSheet() throws -> NSSavePanel {
        func visible() -> NSSavePanel? { NSApp.windows.compactMap { $0 as? NSSavePanel }.first { $0.isVisible } }
        try wait("Save As sheet") { visible() != nil }
        return visible()!
    }

    static func wait(_ reason: String, timeout: Double = 5, until ready: () -> Bool) throws {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05),
                                           inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            NSApp.updateWindows()
            if ready() { return }
        } while Date() < end
        throw Failure("timeout waiting for \(reason)")
    }

    struct Failure: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }
}
