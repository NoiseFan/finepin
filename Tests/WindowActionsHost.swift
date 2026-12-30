
@MainActor
private final class WindowSavePanel {
    static var destination: URL?
    static var requests = 0
    var title = ""
    var nameFieldStringValue = ""
    var allowedContentTypes: [UTType] = []
    var canCreateDirectories = false
    var url: URL? { Self.destination }
    func orderOut(_ sender: Any?) {}
    func beginSheetModal(for window: NSWindow, completionHandler: (NSApplication.ModalResponse) -> Void) {
        if window.isVisible { WindowActionsHost.unexpected("visible window") }
        Self.requests += 1
        completionHandler(url == nil ? .cancel : .OK)
    }
}

// Only the window and its activation are substituted. Validate the real
// editor handoff and deserialize the editable document at the destination.
@MainActor
private final class ScreenshotEditor {
    static var reject = false
    var onClose: (() -> Void)?
    let source: EditorSource
    var document: EditorDocument?
    let focused = true
    let focusState = "synthetic"

    init(source: EditorSource, directory: URL, clipboard: NSPasteboard, screen: NSScreen?,
         longImage: Bool = false, repin: ((EditorDocument) -> Bool)? = nil) {
        self.source = source
    }

    func bringForward() {}
    func discard() { onClose = nil }
    func accept(sourceDismissed: Bool) throws {
        if Self.reject { throw AnnotationHandoff.ValidationError.destinationNotFocused }
        let accepted = try source.handoff(sourceDismissed: sourceDismissed, destinationFocused: focused)
        document = try EditorDocument(source: source, accepted: accepted)
    }
}

private extension RegionCaptureController {
    var fixtureClosed: Bool { panels.isEmpty && windowCaptureTask == nil && savePanel == nil }
    var fixtureEditor: ScreenshotEditor? { editor }

    // Ensure a window capture never replaces a prior region in the R history.
    func verifyRegionHistory(_ image: CGImage, record: Bool) throws {
        let screen = FrozenDisplay(frame: CGRect(x: 0, y: 0, width: 960, height: 740), scale: 2, id: 42, image: image)
        presentSelection(for: [screen], regionOnly: true)
        let panel = try require(panels.first)
        let view = try require(panel.contentView as? SelectionOverlayView)
        let rect = CGRect(x: 96, y: 74, width: 288, height: 148)
        if record { updateSelection(rect, on: panel) }
        else {
            let display = try require(displaySnapshots[42])
            let pixels = try require(captureSession.restoreCandidate(for: display))
            try checkEqual(pixels, SelectionRect(x: 256, y: 1120, width: 768, height: 320))
        }
        try check(!panel.isVisible && (record ? view.selection == rect : view.selection == nil))
        cancelSession()
    }

    func fixture(_ image: CGImage, shift: Bool, cancel: Bool = false) async throws -> WindowActionsView? {
        try check(fixtureClosed)
        WindowActionsHost.image = image
        let first = CGRect(x: 0, y: 0, width: 960, height: 740)
        let second = CGRect(x: -960, y: 0, width: 960, height: 740)
        presentSelection(for: [.init(frame: first, scale: 2, id: 42, image: image),
                               .init(frame: second, scale: 2, id: 43, image: image)], regionOnly: true)
        try checkEqual(panels.count, 2)
        try check(panels.allSatisfy { !$0.isVisible })
        let target = try require(panels.last)
        let snapshot = try require((target.contentView as? SelectionOverlayView)?.currentStyles)
        stylePreferences.setWidth(11, for: .rectangle)
        let stale = try require(panels.first?.contentView as? SelectionOverlayView)
        windowSelectionController = FinepinWindowSelectionController(targets: FinepinWindowTargets(frontToBack: [
            .init(id: 10, bounds: CGRect(x: -950, y: 10, width: 120, height: 120)),
            .init(id: 20, bounds: CGRect(x: -790, y: 10, width: 120, height: 120))
        ]))
        for x in shift ? [40, 180] : [40] {
            let point = CGPoint(x: x, y: 40)
            beginWindowPointer(at: point, on: target, shiftHeld: shift)
            endWindowPointer(at: point, on: target, shiftHeld: shift)
        }
        if shift { windowShiftChanged(false) }
        let task = try require(windowCaptureTask)
        if cancel { cancelSession() }
        await task.value
        if cancel { try check(fixtureClosed); return nil }
        try checkEqual(WindowActionsHost.ids, shift ? [10, 20] : [10])
        try checkEqual(panels.count, 1)
        try check(panels.first === target && !target.isVisible)
        let actions = try require(target.contentView as? WindowActionsView)
        actions.layoutSubtreeIfNeeded()
        try check(target.firstResponder === actions.canvas && actions.canvas.document?.image === image)
        try check(!actions.canvas.frame.isEmpty && actions.canvas.document?.scale == 2)
        try checkEqual(actions.canvas.currentStyle, snapshot.style)
        let bar = try require(actions.subviews.compactMap { $0 as? ShotToolbar }.first)
        try check(actions.subviews.count == 3 && !bar.state.canScroll)
        try check(!bar.subviews.contains { $0.accessibilityIdentifier() == "scroll" })
        for key in [UInt16(1), 3, 15] {
            try check(!actions.canvas.performKeyEquivalent(with: WindowActionsHost.key(key)))
        }
        try check(selectedRect == nil && captureSession.selection == nil && scrolling == nil)
        stale.keyDown(with: try WindowActionsHost.key(53))
        try check(!fixtureClosed)
        return actions
    }
}

@main
@MainActor
struct WindowActionsHost {
    static let board = NSPasteboard.withUniqueName()
    static var image: CGImage?
    static var ids = Set<UInt32>()
    static var failures = 0
    static var rejectedEditors = 0
    static func editorFailure() { rejectedEditors += 1 }
    static var retry = false
    static var denyCopy = false
    static let pointer = CGPoint(x: 320, y: 240)
    static let buttons = 0
    static var violation: WindowFixtureFailure?

    static func unexpected(_ reason: String, file: String = #fileID, line: Int = #line) {
        if violation == nil { violation = WindowFixtureFailure(reason, file: file, line: line) }
    }

    @discardableResult
    static func forbiddenAlert() -> NSApplication.ModalResponse {
        unexpected("live alert requested")
        return .alertSecondButtonReturn
    }

    static func forbiddenWindows(_ options: CGWindowListOption, _ id: CGWindowID) -> CFArray? {
        unexpected("desktop discovery requested")
        return nil
    }

    static func dismissFailure(_ reply: (NSApplication.ModalResponse) -> Void) {
        failures += 1
        let again = retry
        retry = false
        reply(again ? .alertFirstButtonReturn : .alertSecondButtonReturn)
    }

    static func write(_ items: [NSPasteboardItem]) -> Bool {
        if denyCopy { denyCopy = false; return false }
        return board.writeObjects(items)
    }

    static func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                    context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                    keyCode: code))
    }

    static func click(_ id: String, _ view: WindowActionsView) throws {
        let bar = try require(view.subviews.compactMap { $0 as? ShotToolbar }.first)
        let button = try require(bar.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == id }, id)
        try check(button.isEnabled, "expected enabled button \(id)")
        button.performClick(nil)
    }

    static func annotate(_ view: WindowActionsView) throws {
        try click("tool.rectangle", view)
        let canvas = view.canvas
        let number = try require(canvas.window).windowNumber
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            let point = canvas.convert(CGPoint(x: x, y: y), to: nil)
            return try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                 windowNumber: number, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        canvas.mouseDown(with: try mouse(.leftMouseDown, 96, 190))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, 306, 345))
        canvas.mouseUp(with: try mouse(.leftMouseUp, 306, 345))
        try check(canvas.document?.canUndo == true)
    }

    static func main() async {
        do {
            try await run()
            if let violation { throw violation }
        } catch {
            fputs("FAIL WindowActionsHost \(error)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    private static func run() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: try require(CommandLine.arguments.dropFirst().first))
        let album = URL(fileURLWithPath: try require(CommandLine.arguments.dropFirst(2).first))
        let suite = "dev.finepin.test.windows." + UUID().uuidString
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = CaptureStylePreferences(defaults)
        preferences.setWidth(11, for: .rectangle)
        preferences.setColor(2, for: .rectangle)
        try check(!FileManager.default.fileExists(atPath: folder.path))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer {
            do { try FileManager.default.removeItem(at: folder) }
            catch { unexpected("temporary directory cleanup failed") }
        }
        let original = try WindowFixture.image(group: true)
        let single = try WindowFixture.image(group: false)
        let controller = RegionCaptureController(outputDirectory: folder, regionClipboard: board, stylePreferences: preferences)
        defer {
            controller.cleanupForTermination()
            board.releaseGlobally()
            image = nil
            if !controller.fixtureClosed { unexpected("controller did not close") }
        }
        try controller.verifyRegionHistory(original, record: true)
        board.clearContents()
        try check(board.setString("private", forType: .string))
        let before = board.changeCount
        _ = try await controller.fixture(original, shift: true, cancel: true)
        preferences.setWidth(9, for: .rectangle)
        let cancelled = try require(await controller.fixture(single, shift: false))
        try annotate(cancelled)
        try checkEqual(cancelled.canvas.currentStyle.width, 9)
        try checkEqual(preferences.width(.rectangle), 11)
        cancelled.canvas.keyDown(with: try key(53))
        try check(controller.fixtureClosed && before == board.changeCount)
        let initial = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        try check(initial.isEmpty)
        print("PASS synthetic 2 displays, cancel without output and drop late window result")

        let actions = try require(await controller.fixture(original, shift: true))
        try click("output.copy", cancelled)
        try check(!controller.fixtureClosed && before == board.changeCount)
        try annotate(actions)
        try WindowFixture.savePreview(actions, in: album)
        let expected = try require(actions.canvas.document?.outputPNG())
        try check(expected != original.screenshotPNG(), "annotation missing from output")
        var plain = try require(actions.canvas.document)
        plain.markup.selected = nil
        try checkEqual(plain.outputPNG(), expected)
        let previewSize = actions.canvas.bounds.size
        try check(actions.canvas.performKeyEquivalent(with: key(1, .command)))
        try check(WindowSavePanel.requests == 1 && actions.canvas.window?.firstResponder === actions.canvas)
        try check(actions.canvas.document?.canUndo == true && board.changeCount == before)
        try click("output.save", actions)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let first = try require(files.first)
        let saved = try Data(contentsOf: first)
        try WindowFixture.verifySavedRectangle(saved, preview: previewSize)
        try check(controller.fixtureClosed && files.count == 1 && expected == saved && before == board.changeCount)
        print("PASS Shift group, stale actions rejected, Save As dismiss restored focus, Save original PNG")

        let copied = try require(await controller.fixture(original, shift: true))
        try annotate(copied)
        denyCopy = true
        try click("output.copy", copied)
        try check(failures == 1 && !controller.fixtureClosed && copied.canvas.document?.canUndo == true)
        try checkEqual(board.string(forType: .string), "private")
        denyCopy = true
        retry = true
        copied.canvas.keyDown(with: try key(36))
        try check(failures == 2 && controller.fixtureClosed && board.data(forType: .png) == expected)
        print("PASS private clipboard failure restored original, retry committed annotated PNG")

        let badFolder = RegionCaptureController(outputDirectory: first, regionClipboard: board, stylePreferences: preferences)
        defer { badFolder.cleanupForTermination() }
        let failed = try require(await badFolder.fixture(original, shift: true))
        try annotate(failed)
        try click("output.save", failed)
        try check(failures == 3 && failed.canvas.document?.canUndo == true)
        let output = folder.appendingPathComponent("chosen.png")
        WindowSavePanel.destination = output
        retry = true
        try click("output.save", failed)
        let savedAs = try Data(contentsOf: output)
        try check(failures == 4 && badFolder.fixtureClosed && expected == savedAs)
        print("PASS Save failure retained history, Save As retry committed matching full-resolution PNG")
        let transfer = try require(await controller.fixture(original, shift: true))
        try annotate(transfer)
        try click("tool.arrow", transfer)
        let style = ShapeStyle(rgb: 0x55CCAA, width: 15)
        transfer.canvas.setStyle(style)
        try click("undo", transfer)
        ScreenshotEditor.reject = true
        try check(transfer.canvas.performKeyEquivalent(with: key(31, .command)))
        for _ in 0..<100 where controller.fixtureEditor != nil { await Task.yield() }
        try check(rejectedEditors == 1 && !controller.fixtureClosed && transfer.canvas.document?.canRedo == true)
        ScreenshotEditor.reject = false
        try click("output.editor", transfer)
        for _ in 0..<100 where !controller.fixtureClosed { await Task.yield() }
        let editor = try require(controller.fixtureEditor)
        var doc = try require(editor.document)
        try check(controller.fixtureClosed && doc.image === original && doc.scale == 2 && doc.canRedo)
        try checkEqual(doc.markup.style, style)
        doc.redo()
        try checkEqual(doc.outputPNG(), expected)
        editor.onClose?()
        try controller.verifyRegionHistory(original, record: false)
        print("PASS failed handoff, editor source and redo, temporary styles, prior region retained")

        let small = try require(await controller.fixture(single, shift: false))
        try click("output.copy", small)
        try checkEqual(board.data(forType: .png), single.screenshotPNG())
        try check(controller.fixtureClosed)
        let drafting = try require(await controller.fixture(single, shift: false))
        try click("tool.text", drafting)
        let text = "One window"
        let range = NSRange(location: 4, length: 6)
        drafting.canvas.beginText(PendingText(originalID: nil, origin: CGPoint(x: 250, y: 350), content: text,
                                             selection: range, style: drafting.canvas.currentStyle))
        try click("output.editor", drafting)
        for _ in 0..<100 where !controller.fixtureClosed { await Task.yield() }
        let receiver = try require(controller.fixtureEditor)
        try checkEqual(receiver.source.draft?.content, text)
        try checkEqual(receiver.source.draft?.selection, range)
        try checkEqual(receiver.document?.handoff?.focus, .annotationInput)
        try checkEqual(receiver.document?.size, CGSize(width: 2240, height: 1344))
        receiver.onClose?()
        print("PASS unmodified single-window copy, draft content and annotation input selection")
        try await CaptureEntryChecks.run(defaults: defaults, board: board, image: single, folder: folder)
        try RegionHighlightChecks.run(preferences: preferences, image: single, album: album)
        try await checkRedactions(controller, image: single, folder: folder)
        try await checkEllipseOutputs(controller, image: single, folder: folder, album: album)
        try await checkFreehandOutputs(controller, image: single, folder: folder, album: album)
    }

    private static func checkFreehandOutputs(_ controller: RegionCaptureController, image: CGImage,
                                             folder: URL, album: URL) async throws {
        func annotated() async throws -> WindowActionsView {
            let actions = try require(await controller.fixture(image, shift: false))
            let canvas = actions.canvas
            let controls = try require(actions.subviews.compactMap { $0 as? ShapeStyleControls }.first)
            try click("tool.pen", actions)
            try check(canvas.selectedTool == .pen && canvas.currentStyle == ShapeStyle())
            try WindowFixture.draw(canvas, from: CGPoint(x: 295, y: 965), to: CGPoint(x: 1030, y: 640))
            try click("tool.highlighter", actions)
            let ink = ShapeStyle(rgb: 0xFFD64B, width: 20)
            try check(canvas.selectedTool == .highlighter && canvas.currentStyle == ink && !controls.isHidden)
            let dial = try require(controls.subviews.first { $0.accessibilityIdentifier() == "highlighter.width" })
            try check(dial.accessibilityValue() as? String == "20 px")
            let center = dial.convert(CGPoint(x: dial.bounds.midX, y: dial.bounds.midY), to: nil)
            dial.mouseDown(with: try WindowFixture.event(.leftMouseDown, at: center))
            for (dx, expected) in [(-128, 5), (40000, 9999), (8, 22), (0, 20)] {
                let point = CGPoint(x: center.x + CGFloat(dx), y: center.y)
                dial.mouseDragged(with: try WindowFixture.event(.leftMouseDragged, at: point))
                try checkEqual(canvas.currentStyle.width, expected)
            }
            dial.mouseUp(with: try WindowFixture.event(.leftMouseUp, at: center))
            dial.mouseExited(with: try WindowFixture.event(.mouseMoved, at: center))
            try WindowFixture.draw(canvas, from: CGPoint(x: 275, y: 510), to: CGPoint(x: 1075, y: 510))
            try checkEqual(canvas.document?.markup.marks.map(\.style), [ShapeStyle(), ink])
            try check(canvas.document?.markup.selected == 1)
            let blue = try require(controls.subviews.first { $0.accessibilityIdentifier() == "highlighter.blue" } as? NSButton)
            blue.performClick(nil)
            try check(canvas.document?.markup.marks.last?.style == ink && canvas.currentStyle.rgb == ShapeStyle.palette[4])
            return actions
        }

        let copy = try await annotated()
        try WindowFixture.savePreview(copy, in: album, tool: .highlighter, name: "freehand.png")
        var plain = try require(copy.canvas.document)
        plain.markup.selected = nil
        let expected = try require(plain.outputPNG())
        try check(expected != image.screenshotPNG())
        let prior = board.changeCount
        try click("output.copy", copy)
        try check(controller.fixtureClosed && board.changeCount != prior && board.data(forType: .png) == expected)
        let existing = try Set(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))
        let save = try await annotated()
        try click("output.save", save)
        let created = try Set(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)).subtracting(existing)
        let file = try require(created.first)
        try check(controller.fixtureClosed && created.count == 1 && Data(contentsOf: file) == expected)
        try FileManager.default.removeItem(at: file)
        print("PASS freehand styles and dial bounds, private Copy and file Save match the unselected document")
    }

    private static func checkEllipseOutputs(_ controller: RegionCaptureController, image: CGImage,
                                            folder: URL, album: URL) async throws {
        func annotated() async throws -> WindowActionsView {
            let actions = try require(await controller.fixture(image, shift: false))
            try click("tool.circle", actions)
            let canvas = actions.canvas
            let palette = try require(actions.subviews.compactMap { $0 as? ShapeStyleControls }.first)
            let dial = try require(palette.subviews.first { $0.accessibilityIdentifier() == "ellipse.width" })
            try check(canvas.selectedTool == .circle && canvas.currentStyle == ShapeStyle())
            try check(!palette.isHidden && dial.accessibilityValue() as? String == "4 px")
            try WindowFixture.draw(canvas, from: CGPoint(x: 210, y: 490), to: CGPoint(x: 910, y: 1050))
            let yellow = try require(palette.subviews.first { $0.accessibilityIdentifier() == "ellipse.yellow" } as? NSButton)
            yellow.performClick(nil)
            for _ in 0..<4 { try check(dial.accessibilityPerformIncrement()) }
            try WindowFixture.draw(canvas, from: CGPoint(x: 1180, y: 220), to: CGPoint(x: 1740, y: 512), square: true)
            try checkEqual(canvas.document?.markup.marks.map(\.style), [ShapeStyle(), ShapeStyle(rgb: 0xFFD64B, width: 8)])
            try check(canvas.document?.markup.selected == 1 && dial.accessibilityValue() as? String == "8 px")
            return actions
        }
        let copy = try await annotated()
        try WindowFixture.savePreview(copy, in: album, tool: .circle, name: "ellipse.png")
        var plain = try require(copy.canvas.document)
        plain.markup.selected = nil
        let expected = try require(plain.outputPNG())
        try check(expected != image.screenshotPNG())
        let prior = board.changeCount
        try click("output.copy", copy)
        try check(controller.fixtureClosed && board.changeCount != prior && board.data(forType: .png) == expected)
        let existing = try Set(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))
        let save = try await annotated()
        try click("output.save", save)
        let created = try Set(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)).subtracting(existing)
        let file = try require(created.first)
        try check(controller.fixtureClosed && created.count == 1 && Data(contentsOf: file) == expected)
        try FileManager.default.removeItem(at: file)
        print("PASS ellipse and Shift circle, private Copy and file Save match the unselected document")
    }

    private static func checkRedactions(_ controller: RegionCaptureController, image: CGImage, folder: URL) async throws {
        let base = try require(image.cropping(to: CGRect(x: 48, y: 120, width: 640, height: 480)))
        let hidden = TextAnnotation(id: UUID(), origin: CGPoint(x: 90, y: 92), content: "TOKEN", scale: 2)
        let text = ShapeMark(text: hidden, style: ShapeStyle(width: 18))
        let box = ShapeMark(rect: CGRect(x: 82, y: 72, width: 200, height: 100), style: ShapeStyle(width: 8))
        let mosaic = ShapeMark(mosaic: CGRect(x: 40, y: 40, width: 300, height: 180), block: 24)
        let second = ShapeMark(mosaic: CGRect(x: 170, y: 82, width: 300, height: 200), block: 8)
        let highlight = ShapeMark(highlight: CGRect(x: 258, y: 118, width: 320, height: 200), style: ShapeStyle(width: 0))
        var reference = EditorDocument(crop: base, scale: 2)
        for mark in [mosaic, second, highlight] { reference.markup.commit(mark, replacing: nil) }
        let expected = try require(reference.outputPNG())
        func maskedWindow() async throws -> WindowActionsView {
            let view = try require(await controller.fixture(base, shift: false))
            try click("tool.regionHighlight", view)
            for mark in [text, box, mosaic, second, highlight] {
                view.canvas.document?.markup.commit(mark, replacing: nil)
            }
            let doc = try require(view.canvas.document)
            try check(doc.outputPNG() == expected && doc.markup.selectedHighlight == highlight)
            let pin = try require(PinFrame(doc))
            try check(ScreenshotFile.rasterOnlyPNG(require(pin.preview.screenshotPNG())) == expected)
            return view
        }
        let copy = try await maskedWindow()
        let prior = board.changeCount
        try click("output.copy", copy)
        try check(controller.fixtureClosed && board.changeCount != prior && board.data(forType: .png) == expected)
        func files() throws -> Set<URL> {
            Set(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))
        }
        let existing = try files()
        let save = try await maskedWindow()
        try click("output.save", save)
        let created = try files().subtracting(existing)
        let file = try require(created.first)
        try check(controller.fixtureClosed && created.count == 1 && Data(contentsOf: file) == expected)
        try FileManager.default.removeItem(at: file)
        let transfer = try await maskedWindow()
        try click("output.editor", transfer)
        for _ in 0..<100 where !controller.fixtureClosed { await Task.yield() }
        let editor = try require(controller.fixtureEditor)
        try check(controller.fixtureClosed && editor.document?.outputPNG() == expected)
        editor.onClose?()
        print("PASS masked annotations remain hidden in private Copy, file Save, static pin and editor handoff")
    }
}
