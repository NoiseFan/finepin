
// This file shares the private controller extension in the hidden window
// host. The harness supplies PNG bytes and never launches a system picker.
@MainActor
private final class PickerHarness {
    var reply: SystemCapturePicker.Reply?
    var output: URL?
    var options: [String] = []
    var launches = 0
    var denyLaunch = false
    var cancellations = 0

    func launch(_ arguments: [String], _ completion: @escaping SystemCapturePicker.Reply) throws -> @MainActor () -> Void {
        try check(reply == nil)
        let file = try require(arguments.last, "missing destination")
        output = URL(fileURLWithPath: file)
        let attributes = try FileManager.default.attributesOfItem(atPath: try require(output).deletingLastPathComponent().path)
        try checkEqual(attributes[.posixPermissions] as? Int, 0o700)
        if denyLaunch { throw WindowFixtureFailure("simulated process launch failure") }
        options = Array(arguments.dropLast())
        launches += 1
        reply = completion
        return { [weak self] in
            self?.cancellations += 1
            self?.reply = nil
        }
    }

    func finish(_ data: Data?, on display: CaptureDisplay, status: Int32 = 0) throws {
        let call = try require(reply)
        let file = try require(output)
        reply = nil
        if let data { try data.write(to: file, options: .withoutOverwriting) }
        call(status, display)
        try check(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path),
                  "picker directory was not removed")
    }
}

private extension RegionCaptureController {
    func supplySnapshots(token: UUID) throws {
        let image = try require(CaptureEntryChecks.snapshot)
        let other = try require(image.cropping(to: CGRect(x: 0, y: 0, width: 1120, height: 672)))
        let displays = [CaptureEntryChecks.left, CaptureEntryChecks.right].map {
            FrozenDisplay(frame: $0.frame, scale: $0.scale, id: $0.id,
                          image: $0.id == CaptureEntryChecks.left.id ? other : image)
        }
        showSnapshots(displays, token: token)
    }

    var fixturePanel: SelectionOverlayPanel? { panels.first }
    var fixturePickerRunning: Bool { request != nil }
    func waitForSnapshot() async { await snapshotTask?.value }

    func verifyDirectEditor(image: CGImage, kind: ManualCapture) async throws {
        try check(panels.isEmpty, "direct editor must skip the overlay")
        for _ in 0..<100 where editor?.document == nil { await Task.yield() }
        let destination = try require(editor)
        let document = try require(destination.document)
        try checkEqual(document.size, CGSize(width: image.width, height: image.height))
        try checkEqual(document.scale, 2)
        try checkEqual(document.markup.style.width, 11)
        try check(!document.canUndo && !document.canRedo && document.offset == .zero)
        if kind != .fullScreen {
            try CaptureEntryChecks.verifyEdges(document, opaque: kind == .window)
        }
        try check(!sessionActive)
        try check(!CaptureEntryChecks.settingsVisible)
        destination.onClose?()
        try check(editor == nil && CaptureEntryChecks.settingsVisible)
    }
}

@MainActor
enum CaptureEntryChecks {
    static let left = CaptureDisplay(id: 108, frame: CGRect(x: -960, y: 0, width: 960, height: 740), scale: 2)
    static let right = CaptureDisplay(id: 109, frame: CGRect(x: 0, y: 0, width: 960, height: 740), scale: 2)
    static var pointer = left
    static var snapshot: CGImage?
    static var allowed = true
    static var errors = 0
    static weak var settingsWindow: NSWindow?
    static var settingsVisible = true

    static func restore(_ window: NSWindow) {
        if settingsWindow !== window || settingsVisible || window.isVisible {
            WindowActionsHost.unexpected("incorrect settings restoration")
        }
        settingsVisible = true
    }

    // Simulate a transparent margin, half-transparent shadow and solid
    // content. Only the window picker should composite the image on white.
    private static func pickerImage(_ original: CGImage) throws -> CGImage {
        let context = try WindowFixture.bitmap(width: original.width, height: original.height)
        context.draw(original, in: CGRect(x: 0, y: 0, width: original.width, height: original.height))
        context.clear(CGRect(x: 0, y: 0, width: 8, height: original.height))
        context.setFillColor(gray: 0, alpha: 0.5)
        context.fill(CGRect(x: 4, y: 0, width: 4, height: original.height))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 8, y: 0, width: 4, height: original.height))
        return try require(context.makeImage())
    }

    static func verifyEdges(_ document: EditorDocument, opaque: Bool) throws {
        let png = try require(document.outputPNG())
        let source = try require(CGImageSourceCreateWithData(png as CFData, nil))
        let decoded = try require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        if opaque { try check(document.image.colorSpace?.name == CGColorSpace.sRGB) }
        for image in [document.image, decoded] {
            try checkEqual(image.width, document.image.width)
            try checkEqual(image.height, document.image.height)
            let row = CGRect(x: 0, y: 0, width: 12, height: 1)
            let context = try WindowFixture.bitmap(width: 12, height: 1)
            context.draw(try require(image.cropping(to: row)), in: row)
            let bytes = Data(bytes: try require(context.data), count: 48)
            func pixel(_ x: Int) -> [UInt8] { (0..<4).map { bytes[x * 4 + $0] } }
            try checkEqual(pixel(2), opaque ? [255, 255, 255, 255] : [0, 0, 0, 0])
            let shadow = pixel(6)
            try checkEqual(shadow[3], opaque ? 255 : 128)
            try check(shadow.prefix(3).allSatisfy { opaque ? (127...128).contains($0) : $0 == 0 },
                      "unexpected shadow \(shadow)")
            try checkEqual(pixel(10), [255, 0, 0, 255])
        }
    }

    static func run(defaults: UserDefaults, board: NSPasteboard, image: CGImage, folder: URL) async throws {
        let harness = PickerHarness()
        let picker = SystemCapturePicker(launch: harness.launch)
        let preferences = CaptureDestinationPreferences(defaults)
        let styles = CaptureStylePreferences(defaults)
        let controller = RegionCaptureController(outputDirectory: folder, regionClipboard: board,
                                                 destinationPreferences: preferences, picker: picker,
                                                 stylePreferences: styles)
        let settings = CaptureSettingsWindow(pinMenu: PinModeMenu(preferences: PinPreferences(defaults)),
                                             defaults: defaults) { kind, window in
            controller.capture(kind, from: window)
        }
        let window = settings.entryFixtureWindow
        settingsWindow = window
        defer { window.close() }
        let content = (window.contentView as? NSScrollView)?.documentView ?? window.contentView
        let view = try require(content as? CaptureSettingsView)
        snapshot = image
        defer {
            controller.cleanupForTermination()
            snapshot = nil
        }
        let buttons = view.subviews.compactMap { ($0 as? NSBox)?.contentView }
            .flatMap { $0.subviews.compactMap { $0 as? NSButton } }
        func click(_ kind: ManualCapture) throws {
            let button = try require(buttons.first { $0.identifier?.rawValue == kind.rawValue })
            try check(button.isEnabled && view.window === window && !window.isVisible)
            button.performClick(nil)
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let writes = board.changeCount
        let data = NSMutableData()
        let writer = try require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try pickerImage(image),
                                   [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary)
        try check(CGImageDestinationFinalize(writer))
        let png = data as Data

        allowed = false
        for kind in ManualCapture.allCases { try click(kind) }
        try check(!controller.fixturePickerRunning && harness.launches == 0 && controller.fixtureClosed && settingsVisible)
        allowed = true
        preferences.destination = .quickActions
        try click(.region)
        try check(!settingsVisible)
        await controller.waitForSnapshot()
        let overlay = try require(controller.fixturePanel?.contentView as? SelectionOverlayView)
        try check(!overlay.showsRegionToolbar && overlay.selection == nil && overlay.window?.isVisible == false)
        overlay.keyDown(with: try WindowActionsHost.key(53))
        try check(controller.fixtureClosed && settingsVisible)

        try click(.window)
        try click(.fullScreen)
        try checkEqual(harness.launches, 1)
        try checkEqual(harness.options, ManualCapture.Picker.window.arguments)
        preferences.destination = .editor
        try harness.finish(png, on: right)
        let fixed = try require(controller.fixturePanel?.contentView as? WindowActionsView)
        try checkEqual(fixed.window?.frame, right.frame)
        try checkEqual(fixed.canvas.document?.size, CGSize(width: image.width, height: image.height))
        try verifyEdges(require(fixed.canvas.document), opaque: true)
        try check(fixed.window?.isVisible == false && !settingsVisible)
        fixed.canvas.keyDown(with: try WindowActionsHost.key(53))
        try check(controller.fixtureClosed && settingsVisible)
        print("PASS permission gate, region waiting, reentry and window picker display with frozen destination")

        preferences.destination = .quickActions
        pointer = left
        try click(.fullScreen)
        pointer = right
        await controller.waitForSnapshot()
        let selected = try require(controller.fixturePanel?.contentView as? SelectionOverlayView)
        try checkEqual(selected.displayID, left.id)
        try check(selected.showsRegionToolbar && selected.selection == selected.bounds && selected.window?.isVisible == false)
        let initial = try require(selected.selectedPixels)
        let panel = try require(selected.window)
        try checkEqual(initial.size, CGSize(width: 1120, height: 672))
        func drag(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                          windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let start = CGPoint(x: 1, y: 1)
        let end = CGPoint(x: 120, y: 90)
        selected.mouseDown(with: try drag(.leftMouseDown, start))
        selected.mouseDragged(with: try drag(.leftMouseDragged, end))
        selected.mouseUp(with: try drag(.leftMouseUp, end))
        let smaller = try require(selected.selectedPixels)
        try check(smaller.width < initial.width && smaller.height < initial.height, "unchanged selection \(smaller)")
        selected.keyDown(with: try WindowActionsHost.key(53))
        try check(controller.fixtureClosed && settingsVisible)
        print("PASS click-time full screen display and adjustable full image selection")

        preferences.destination = .editor
        for kind in ManualCapture.allCases {
            try click(kind)
            if kind == .fullScreen {
                await controller.waitForSnapshot()
            } else {
                let mode: ManualCapture.Picker = kind == .window ? .window : .region
                try checkEqual(harness.options, mode.arguments)
                let click = CaptureDisplay(id: left.id, frame: left.frame, scale: 1)
                try harness.finish(png, on: click)
            }
            try await controller.verifyDirectEditor(image: image, kind: kind)
        }
        print("PASS region, window and full screen directly open the full-size editor")
        print("PASS window white surround, translucent shadow, solid content and PNG, region alpha unchanged")

        controller.captureRegion()
        try harness.finish(nil, on: left, status: 1)
        try check(controller.fixtureClosed && !controller.fixturePickerRunning && errors == 0)
        try click(.window)
        try harness.finish(Data([0, 1, 2]), on: left)
        try check(errors == 1 && !controller.fixturePickerRunning && settingsVisible)
        try click(.window)
        let late = try require(harness.reply)
        let temporary = try require(harness.output).deletingLastPathComponent()
        controller.cleanupForTermination()
        try checkEqual(harness.cancellations, 1)
        try check(!FileManager.default.fileExists(atPath: temporary.path) && !settingsVisible)
        settingsVisible = true
        try click(.window)
        late(0, right)
        try check(controller.fixturePickerRunning && errors == 1)
        try harness.finish(nil, on: left, status: 1)
        try check(controller.fixtureClosed && !controller.fixturePickerRunning && settingsVisible)
        try check(board.changeCount == writes && files == FileManager.default.contentsOfDirectory(atPath: folder.path))
        harness.denyLaunch = true
        try click(.window)
        let failedPath = try require(harness.output)
        try check(errors == 2 && controller.fixtureClosed && !controller.fixturePickerRunning && settingsVisible)
        try check(!FileManager.default.fileExists(atPath: failedPath.deletingLastPathComponent().path))
        harness.denyLaunch = false
        pointer = CaptureDisplay(id: 999, frame: left.frame, scale: 2)
        try click(.fullScreen)
        await controller.waitForSnapshot()
        try check(errors == 3 && settingsVisible && !controller.fixturePickerRunning)
        pointer = left
        ScreenshotEditor.reject = true
        try click(.fullScreen)
        await controller.waitForSnapshot()
        for _ in 0..<100 where controller.fixtureEditor != nil { await Task.yield() }
        ScreenshotEditor.reject = false
        try check(errors == 4 && settingsVisible && controller.fixtureEditor == nil && !controller.fixturePickerRunning)
        try click(.window)
        try harness.finish(nil, on: right, status: 1)
        try check(errors == 4 && settingsVisible && !controller.fixturePickerRunning)
        print("PASS missing display, editor rejection, settings restoration requests and retry")
        try check(board.changeCount == writes && files == FileManager.default.contentsOfDirectory(atPath: folder.path))
        print("PASS Escape, invalid PNG, launch failure, shutdown and late reply cleanup without user output")
    }
}
