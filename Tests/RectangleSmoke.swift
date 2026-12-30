import AppKit

extension RegionToolbarSmoke {
    static func exerciseRectangle(_ controller: RegionCaptureController, board: NSPasteboard, folder: URL,
                                  interactive: Bool) throws {
        if interactive { try manualRectangle(controller) }
        let view = try selectedOverlay(controller)
        let canvas = try chooseRectangle(view)
        let toolbar = view.subviews.compactMap { $0 as? ShotToolbar }.first!
        let panel = view.subviews.compactMap { $0 as? ShapeStyleControls }.first!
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
        precondition(editor.document?.markup.style == ShapeStyle(rgb: 0x34C759, width: 6))
        try editorButtons(editor)[1].performClick(nil)
        precondition(editor.document?.renderedImage()?.screenshotPNG() == resized)
        let styles = editor.superview!.subviews.compactMap { $0 as? ShapeStyleControls }.first!
        let slider = styles.subviews.compactMap { $0 as? NSSlider }.first!
        for value in [60, 40, 60, 9999, 1, 6] {
            slider.doubleValue = log(Double(value))
            precondition(slider.sendAction(slider.action, to: slider.target))
            precondition(editor.document?.markup.style.width == value && editor.window?.firstResponder === editor)
        }
        try draw(editor, from: CGPoint(x: 166, y: 74), to: CGPoint(x: 227, y: 132))
        let marks = editor.document!.markup.marks
        precondition(marks.count == 2 && marks[0].style == ShapeStyle() && marks[1].style.width == 6)
        let remove = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: editor.window!.windowNumber, context: nil,
                                      characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 117)!
        editor.keyDown(with: remove)
        precondition(editor.document?.renderedImage()?.screenshotPNG() == resized)
        try editorButtons(editor)[0].performClick(nil)
        precondition(editor.document?.markup.marks == marks)
        let copy = try freshCopy(on: board, from: editor.window) { try editorButtons(editor)[5].performClick(nil) }
        try assertClean(copy, expected: [
            ShapeMark(rect: CGRect(x: 40, y: 32, width: 111, height: 76), style: ShapeStyle()),
            ShapeMark(rect: CGRect(x: 166, y: 74, width: 61, height: 58),
                          style: ShapeStyle(rgb: 0x34C759, width: 6))
        ])
        print("PASS rectangle gesture, style, Esc, resize undo, transfer redo, width, delete, clean editor copy")

        for save in [false, true] {
            let fresh = try selectedOverlay(controller)
            let local = try chooseRectangle(fresh)
            precondition(local.document!.markup.style == ShapeStyle() && !local.document!.canUndo)
            try draw(local, from: CGPoint(x: 24, y: 24), to: CGPoint(x: 104, y: 84))
            try draw(local, from: CGPoint(x: 44, y: 24), to: CGPoint(x: 60, y: 32))
            local.setStyle(ShapeStyle(rgb: 0x34C759, width: 6))
            let previous = Set(try files(in: folder))
            let data: Data?
            if save {
                try controls(fresh)[2].performClick(nil)
                let new = Set(try files(in: folder)).subtracting(previous)
                guard new.count == 1, let file = new.first else { throw Failure("no region file") }
                data = try Data(contentsOf: file)
            } else {
                data = try freshCopy(on: board, from: fresh.window) { try controls(fresh)[4].performClick(nil) }
            }
            try assertClean(data, expected: [ShapeMark(rect: moved, style: ShapeStyle())])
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

    static func assertClean(_ data: Data?, expected marks: [ShapeMark]) throws {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == 256, image.height == 144 else { throw Failure("unexpected output") }
        let bitmap = CGContext(data: nil, width: 256, height: 144, bitsPerComponent: 8, bytesPerRow: 1024,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: 256, height: 144))
        // Independent, pixel-center masks for the axis-aligned fixture strokes.
        // This covers the old geometry, handles, dashes and every background pixel.
        let bytes = bitmap.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<144 {
            for x in 0..<256 {
                let point = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
                var expected = colors[(x >= 128 ? 1 : 0) + (y >= 72 ? 2 : 0)]
                for mark in marks {
                    let half = CGFloat(mark.style.width) / 2
                    guard let rect = mark.rect else { throw Failure("expected rectangle") }
                    let outer = rect.insetBy(dx: -half, dy: -half)
                    let inner = rect.insetBy(dx: half, dy: half)
                    if outer.contains(point), !inner.contains(point) {
                        let rgb = mark.style.rgb
                        expected = NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
                    }
                }
                let offset = (y * 256 + x) * 4
                guard abs(CGFloat(bytes[offset]) - expected.redComponent * 255) <= 1,
                      abs(CGFloat(bytes[offset + 1]) - expected.greenComponent * 255) <= 1,
                      abs(CGFloat(bytes[offset + 2]) - expected.blueComponent * 255) <= 1,
                      bytes[offset + 3] == 255 else { throw Failure("dirty output at (\(x), \(y))") }
            }
        }
    }

    static func manualRectangle(_ controller: RegionCaptureController) throws {
        let quick = try selectedOverlay(controller)
        fputs("Select Rectangle, draw, move and resize. Undo the resize, then open the editor.\n", stderr)
        func waitForMark(after count: Int) throws -> ShapeMark {
            try wait("rectangle operation \(count)", timeout: 90) {
                guard let markup = quick.canvas?.document?.markup else { return false }
                return (try? markup.history().undoCount) == count
            }
            guard let markup = quick.canvas?.document?.markup, markup.marks.count == 1 else {
                throw Failure("expected exactly one rectangle")
            }
            return markup.marks[0]
        }
        let created = try waitForMark(after: 1)
        let moved = try waitForMark(after: 2)
        let resized = try waitForMark(after: 3)
        guard let originalRect = created.rect, let movedRect = moved.rect, let resizedRect = resized.rect,
              created.style == ShapeStyle(), originalRect.origin != movedRect.origin,
              originalRect.size == movedRect.size, resizedRect.size != movedRect.size,
              moved.style == created.style, resized.style == created.style else {
            throw Failure("expected one red rectangle, move, then resize")
        }
        try wait("interactive handoff", timeout: 90) { quick.window?.isVisible != true }
        let editor = try focusedCanvas()
        guard let before = editor.document, before.canRedo, before.canUndo,
              before.markup.selected == 0, before.markup.marks == [moved] else {
            throw Failure("expected the moved rectangle and pending resize after handoff")
        }
        fputs("Redo the resize, then delete the selected rectangle and close the editor.\n", stderr)
        try wait("redo resize", timeout: 90) { editor.document?.canRedo == false }
        guard let after = editor.document, after.markup.selected == 0,
              after.markup.marks == [resized], after.canUndo else {
            throw Failure("missing redo: expected exactly one selected rectangle matching the resized geometry and style")
        }
        try assertClean(after.renderedImage()?.screenshotPNG(), expected: [resized])
        print("PASS observed resized mark after redo, geometry=\(resizedRect) style=\(resized.style.hex) width=\(resized.style.width)")
        try wait("delete mark", timeout: 90) { editor.document?.markup.marks.isEmpty == true }
        try checkPNG(editor.document!.renderedImage()!.screenshotPNG()!)
        try wait("close rectangle window", timeout: 90) { editor.window?.isVisible != true }
        print("PASS interactive rectangle handoff, redo and delete")
    }
}
