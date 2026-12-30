import AppKit

extension RegionToolbarSmoke {
    static func exerciseRectangle(_ controller: RegionCaptureController, board: NSPasteboard, folder: URL,
                                  interactive: Bool) throws {
        if interactive { try manualRectangle(controller) }
        let view = try selectedOverlay(controller)
        let canvas = try chooseRectangle(view)
        let toolbar = view.subviews.compactMap { $0 as? ShotToolbar }.first!
        let panel = view.subviews.compactMap { $0 as? RectangleStyleControls }.first!
        precondition(!panel.isHidden && view.bounds.contains(panel.frame) && !panel.frame.intersects(toolbar.frame))
        try draw(canvas, from: CGPoint(x: 24, y: 24), to: CGPoint(x: 104, y: 84))
        let red = canvas.document!.renderedImage()!.screenshotPNG()!
        let green = panel.subviews.compactMap { $0 as? NSButton }.first { $0.tag == 0x34C759 }!
        green.performClick(nil)
        precondition(canvas.document?.markup.style.rgb == 0x34C759 && canvas.document?.markup.selected == 0)
        precondition(canvas.document?.renderedImage()?.screenshotPNG() == red)
        let dial = panel.subviews.first { $0.accessibilityIdentifier() == "rectangle.width" }!
        func sample(_ kind: NSEvent.EventType, _ dx: Int) -> NSEvent {
            let point = panel.convert(CGPoint(x: 30 + dx, y: 24), to: nil)
            return NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: 0,
                                      windowNumber: panel.window!.windowNumber, context: nil,
                                      eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        dial.mouseDown(with: sample(.leftMouseDown, 0))
        dial.mouseDragged(with: sample(.leftMouseDragged, 8))
        dial.mouseUp(with: sample(.leftMouseUp, 8))
        precondition(canvas.document?.markup.style.width == 6 && canvas.window?.firstResponder === canvas)
        try draw(canvas, from: CGPoint(x: 44, y: 24), to: CGPoint(x: 60, y: 32))
        let moved = CGRect(x: 40, y: 32, width: 80, height: 60)
        precondition(canvas.document?.markup.marks.first?.rect == moved)
        try draw(canvas, from: CGPoint(x: 120, y: 92), to: CGPoint(x: 151, y: 108))
        let resized = canvas.document!.renderedImage()!.screenshotPNG()!
        precondition(resized != red)
        precondition(canvas.performKeyEquivalent(with: command(6, on: view.window!)))
        precondition(canvas.document?.markup.marks.first?.rect == moved && canvas.document?.canRedo == true)
        try cancelResize(canvas)
        try capturePreview(view, key: "FINEPIN_RECTANGLE_PREVIEW")
        try controls(view)[1].performClick(nil)
        let editor = try focusedCanvas()
        precondition(editor.document?.markup.selected == 0 && editor.document?.canRedo == true)
        precondition(editor.document?.markup.style == RectangleStyle(rgb: 0x34C759, width: 6))
        try editorButtons(editor)[1].performClick(nil)
        precondition(editor.document?.renderedImage()?.screenshotPNG() == resized)
        let styles = editor.superview!.subviews.compactMap { $0 as? RectangleStyleControls }.first!
        let slider = styles.subviews.compactMap { $0 as? NSSlider }.first!
        for value in [60, 40, 60, 9999, 1, 6] {
            slider.doubleValue = log(Double(value))
            precondition(slider.sendAction(slider.action, to: slider.target))
            precondition(editor.document?.markup.style.width == value && editor.window?.firstResponder === editor)
        }
        try draw(editor, from: CGPoint(x: 166, y: 74), to: CGPoint(x: 227, y: 132))
        let marks = editor.document!.markup.marks
        precondition(marks.count == 2 && marks[0].style == RectangleStyle() && marks[1].style.width == 6)
        let remove = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: editor.window!.windowNumber, context: nil,
                                      characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 117)!
        editor.keyDown(with: remove)
        precondition(editor.document?.renderedImage()?.screenshotPNG() == resized)
        try editorButtons(editor)[0].performClick(nil)
        precondition(editor.document?.markup.marks == marks)
        try editorButtons(editor)[5].performClick(nil)
        try assertClean(board.data(forType: .png), point: CGPoint(x: 166, y: 74), style: marks[1].style)
        print("PASS rectangle gesture, style, Esc, resize undo, transfer redo, width, delete, clean editor copy")

        for save in [false, true] {
            let fresh = try selectedOverlay(controller)
            let local = try chooseRectangle(fresh)
            precondition(local.document!.markup.style == RectangleStyle() && !local.document!.canUndo)
            try draw(local, from: CGPoint(x: 24, y: 24), to: CGPoint(x: 104, y: 84))
            try draw(local, from: CGPoint(x: 44, y: 24), to: CGPoint(x: 60, y: 32))
            local.setStyle(RectangleStyle(rgb: 0x34C759, width: 6))
            let previous = Set(try files(in: folder))
            try controls(fresh)[save ? 2 : 4].performClick(nil)
            let data: Data?
            if save {
                let new = Set(try files(in: folder)).subtracting(previous)
                guard new.count == 1, let file = new.first else { throw Failure("no region file") }
                data = try Data(contentsOf: file)
            } else {
                data = board.data(forType: .png)
            }
            try assertClean(data, point: CGPoint(x: 80, y: 32), style: RectangleStyle(), moved: true)
        }
        print("PASS fresh capture reset, clean output on selected region save and copy")
    }

    static func chooseRectangle(_ view: SelectionOverlayView) throws -> EditorCanvas {
        let toolbar = view.subviews.compactMap { $0 as? ShotToolbar }.first!
        let buttons = toolbar.subviews.compactMap { $0 as? NSButton }
        buttons[0].performClick(nil)
        view.layoutSubtreeIfNeeded()
        guard let canvas = view.canvas, view.window?.firstResponder === canvas else {
            throw Failure("rectangle did not focus canvas")
        }
        return canvas
    }

    static func cancelResize(_ canvas: EditorCanvas) throws {
        guard let window = canvas.window, let view = canvas.viewport else { throw Failure("canvas missing") }
        let original = canvas.document!.markup.marks
        func mouse(_ type: NSEvent.EventType, _ x: Int) -> NSEvent {
            let point = canvas.convert(CGPoint(x: view.frame.minX + CGFloat(x), y: view.frame.maxY - 32), to: nil)
            return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        canvas.mouseDown(with: mouse(.leftMouseDown, 40))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, 70))
        precondition(canvas.drawing)
        canvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                              windowNumber: window.windowNumber, context: nil,
                                              characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53)!)
        canvas.mouseUp(with: mouse(.leftMouseUp, 70))
        precondition(!canvas.drawing && window.isVisible && canvas.document?.canRedo == true)
        precondition(canvas.document?.markup.marks == original)
    }

    static func capturePreview(_ view: NSView, key: String) throws {
        guard let path = ProcessInfo.processInfo.environment[key] else { return }
        view.layoutSubtreeIfNeeded()
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }

    static func assertClean(_ data: Data?, point: CGPoint, style: RectangleStyle, moved: Bool = false) throws {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == 256, image.height == 144 else { throw Failure("unexpected output") }
        let bitmap = CGContext(data: nil, width: 256, height: 144, bitsPerComponent: 8, bytesPerRow: 1024,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: 256, height: 144))
        let pixel = (Int(point.y) * 256 + Int(point.x)) * 4
        let bytes = bitmap.data!.assumingMemoryBound(to: UInt8.self)
        precondition(bytes[pixel] == UInt8(style.rgb >> 16) && bytes[pixel + 1] == UInt8((style.rgb >> 8) & 255)
                     && bytes[pixel + 2] == UInt8(style.rgb & 255) && bytes[pixel + 3] == 255)
        if moved {
            // A four-pixel stroke centered on [40,32]–[120,92]. Check every
            // pixel against an independent mask, including the old location,
            // handle centers and the contrasting green selection dashes.
            for y in 0..<144 {
                for x in 0..<256 {
                    let outer = (38..<122).contains(x) && (30..<94).contains(y)
                    let inner = (42..<118).contains(x) && (34..<90).contains(y)
                    let original = colors[(x >= 128 ? 1 : 0) + (y >= 72 ? 2 : 0)]
                    let expected = outer && !inner ? NSColor(srgbRed: 1, green: 59 / 255, blue: 48 / 255, alpha: 1) : original
                    let offset = (y * 256 + x) * 4
                    guard abs(CGFloat(bytes[offset]) - expected.redComponent * 255) <= 1,
                          abs(CGFloat(bytes[offset + 1]) - expected.greenComponent * 255) <= 1,
                          abs(CGFloat(bytes[offset + 2]) - expected.blueComponent * 255) <= 1,
                          bytes[offset + 3] == 255 else { throw Failure("dirty output at (\(x), \(y))") }
                }
            }
        }
    }

    static func manualRectangle(_ controller: RegionCaptureController) throws {
        let quick = try selectedOverlay(controller)
        fputs("Select Rectangle, draw, move and resize. Undo the resize, then open the editor.\n", stderr)
        try wait("interactive rectangle", timeout: 180) { quick.window?.isVisible != true }
        let editor = try focusedCanvas()
        precondition(editor.document?.canRedo == true && editor.document?.canUndo == true)
        fputs("Redo the resize, then delete the selected rectangle and close the editor.\n", stderr)
        try wait("redo resize", timeout: 90) { editor.document?.canRedo == false }
        try wait("delete mark", timeout: 90) { editor.document?.markup.marks.isEmpty == true }
        try wait("close rectangle window", timeout: 90) { editor.window?.isVisible != true }
        print("PASS interactive rectangle handoff, redo and delete")
    }
}
