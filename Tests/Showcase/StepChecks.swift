import AppKit

extension RestoreSelectionSmoke {
    private static func mouse(_ canvas: EditorCanvas, _ kind: NSEvent.EventType, at pixel: CGPoint,
                              count: Int = 1) throws {
        let window = try require(canvas.window, "canvas window")
        let viewport = try require(canvas.viewport, "viewport")
        let center = CGPoint(x: viewport.frame.minX + pixel.x * viewport.scale,
                             y: viewport.frame.maxY - pixel.y * viewport.scale)
        let event = try require(NSEvent.mouseEvent(with: kind, location: canvas.convert(center, to: nil),
                                                   modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                   context: nil, eventNumber: 0, clickCount: count, pressure: 1), "mouse")
        switch kind {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        case .leftMouseUp: canvas.mouseUp(with: event)
        default: throw Failure("unexpected mouse event")
        }
    }

    private static func mark(_ canvas: EditorCanvas, _ pixel: CGPoint, count: Int = 1,
                             to end: CGPoint? = nil) throws {
        try mouse(canvas, .leftMouseDown, at: pixel, count: count)
        if let end { try mouse(canvas, .leftMouseDragged, at: end) }
        try mouse(canvas, .leftMouseUp, at: end ?? pixel, count: count)
    }

    private static func send(_ code: UInt16, to canvas: EditorCanvas, flags: NSEvent.ModifierFlags = []) throws {
        let window = try require(canvas.window, "canvas window")
        let target = try require(window.firstResponder, "first responder")
        let event = try require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: code == 53 ? "\u{1b}" : "", charactersIgnoringModifiers: "",
                                                 isARepeat: false, keyCode: code), "key")
        try check(target === canvas.inputTarget)
        target.keyDown(with: event)
    }

    private static func field(_ canvas: EditorCanvas) throws -> AnnotationTextView {
        let input = try require(canvas.textInput, "step field")
        try check(input.isStep && canvas.window?.firstResponder === input)
        let bubble = try require(canvas.stepBubble, "step bubble")
        let viewport = try require(canvas.viewport, "viewport")
        try check(viewport.frame.insetBy(dx: -0.01, dy: -0.01).contains(bubble.frame), "bubble \(bubble.frame) outside \(viewport.frame)")
        return input
    }

    static func sample(_ view: NSView, named name: String, in folder: URL) throws {
        try check(view.window?.isVisible == false)
        view.layoutSubtreeIfNeeded()
        let bitmap = try require(view.bitmapImageRepForCachingDisplay(in: view.bounds), "sample")
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try require(bitmap.representation(using: .png, properties: [:]), "sample PNG")
        try data.write(to: folder.appendingPathComponent(name + ".png"))
    }

    private static func button(_ id: String, in view: NSView) throws -> NSButton {
        let result = try require(view.subviews.compactMap { $0 as? NSButton }.first {
            $0.accessibilityIdentifier() == id
        }, id)
        try check(result.isEnabled && !result.isHidden, "disabled \(id)")
        return result
    }

    static func checkSteps(_ controller: RegionCaptureController, folder: URL, album: URL) throws {
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let rect = CGRect(x: 100, y: 220, width: 520, height: 180)
        let a = CGPoint(x: 80, y: 72)
        let b = CGPoint(x: 580, y: 96)
        let last = CGPoint(x: 940, y: 134)
        let source = try require(CGContext(data: nil, width: 1600, height: 1200, bitsPerComponent: 8,
                                           bytesPerRow: 0, space: try require(CGColorSpace(name: CGColorSpace.sRGB), "sRGB"),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "image")
        source.setFillColor(ShapeStyle(rgb: 0xD7E1EB).color)
        source.fill(CGRect(x: 0, y: 0, width: 1600, height: 1200))
        source.setFillColor(ShapeStyle(rgb: 0x489196).color)
        source.fill(CGRect(x: 200, y: 440, width: 1040, height: 68))
        let image = try require(source.makeImage(), "image")
        func open() throws -> SelectionOverlayView {
            try check(controller.fixtureClosed)
            controller.presentSelection(for: [.init(frame: frame, scale: 2, id: 42, image: image)], regionOnly: true)
            let view = try require(controller.fixtureOverlay, "hidden region")
            try drag(view, from: rect.origin, to: CGPoint(x: rect.maxX, y: rect.maxY))
            try click("tool.number", in: view)
            view.layoutSubtreeIfNeeded()
            view.layout()
            try check(view.canvas?.selectedTool == .number)
            return view
        }
        let view = try open()
        let quick = try require(view.canvas, "canvas")
        let toolbar = try require(view.subviews.compactMap { $0 as? ShotToolbar }.first, "bar")
        let panel = try require(view.subviews.compactMap { $0 as? ShapeStyleControls }.first, "palette")
        let tool = try button("tool.number", in: toolbar)
        let icon = try require(tool.image?.tiffRepresentation, "number one icon")
        try mark(quick, a, to: b)
        let note = try field(quick)
        try check(quick.document?.markup.selectedStep?.step?.center == a && toolbar.state.nextStep == 2)
        try check(quick.stepBubble?.frame.size == CGSize(width: 216, height: 28),
                  "first bubble \(String(describing: quick.stepBubble?.frame))")
        try check(tool.image?.tiffRepresentation != icon)
        try check(note.accessibilityIdentifier() == "step.comment")
        try check(tool.accessibilityLabel() == String(localized: "toolbar.tool.number"))
        try check(tool.image?.isTemplate == true && toolbar.state.selectedTool == .number)
        note.insertText("First 8", replacementRange: note.selectedRange())
        note.deleteBackward(nil)
        try check(note.string == "First ")
        try sample(view, named: "steps-quick", in: album)
        try send(6, to: quick, flags: .command)
        try check(quick.textInput == nil && quick.document?.markup.selectedStep?.step?.comment == "")
        try send(6, to: quick, flags: [.command, .shift])
        try check(quick.document?.markup.selectedStep?.step?.comment == "First ")
        try mark(quick, b)
        let draft = try field(quick)
        draft.insertText(" ", replacementRange: draft.selectedRange())
        try mark(quick, last)
        let right = try field(quick)
        try check(quick.stepBubble?.frame.maxX ?? .infinity < 470)
        right.insertText("Start", replacementRange: right.selectedRange())
        right.insertNewline(nil)
        right.insertText(String(repeating: "End of a long line. ", count: 60), replacementRange: right.selectedRange())
        try check(right.string.hasPrefix("Start\n") && right.visibleRect.minY > 0, "overflow \(right.visibleRect), frame \(right.frame)")
        try send(53, to: quick)
        try check(quick.textInput == nil && toolbar.state.nextStep == 4 && quick.document?.markup.marks[1].step?.comment == "")
        try button("stepNumber.blue", in: panel).performClick(nil)
        try check(quick.currentStyle.rgb == ShapeStyle.palette[4] && quick.document?.markup.marks[0].style == ShapeStyle())
        try send(117, to: quick)
        try check(toolbar.state.nextStep == 3)
        try click("undo", in: view)
        try check(toolbar.state.nextStep == 4 && quick.document?.markup.selectedStep?.style.rgb == ShapeStyle.palette[4])
        try mouse(quick, .leftMouseDown, at: last)
        try mouse(quick, .leftMouseDragged, at: a)
        try send(53, to: quick)
        try mouse(quick, .leftMouseUp, at: a)
        try check(quick.document?.markup.selectedStep?.step?.center == last)
        print("PASS steps, continuous placement, undo/redo, whitespace, overflow, palette, delete, cancelled movement")

        try mark(quick, a, count: 2)
        let edited = try field(quick)
        let replacement = NSRange(location: 1, length: 3)
        edited.insertText("note", replacementRange: NSRange(location: 6, length: 0))
        edited.setSelectedRange(replacement)
        edited.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: replacement)
        try check(edited.hasMarkedText())
        try click("output.editor", in: view)
        let editor = try require(controller.fixtureEditor, "editor")
        let canvas = editor.stepCanvas
        let limit = Date().addingTimeInterval(2)
        while canvas.document?.handoff == nil && Date() < limit {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        try check(canvas.window?.isVisible == false && canvas.document?.handoff?.draft?.style.tool == .stepNumber)
        let continued = try field(canvas)
        try check(continued.string == "First note" && continued.selectedRange() == replacement)
        try sample(try require(canvas.window?.contentView, "editor root"), named: "steps-editor", in: album)
        continued.insertText("X", replacementRange: continued.selectedRange())
        try send(53, to: canvas)
        try check(canvas.document?.markup.selectedStep?.step?.comment == "FXt note")
        try send(6, to: canvas, flags: .command)
        try check(canvas.document?.markup.selectedStep?.step?.comment == "First ")
        let editorView = try require(canvas.window?.contentView, "editor root")
        let bar = try require(editorView.subviews.compactMap { $0 as? ShotToolbar }.last, "editor outputs")
        try button("output.copy", in: bar).performClick(nil)
        let png = try require(board.data(forType: .png), "editor PNG")
        let result = try require(NSBitmapImageRep(data: png), "output image")
        try check(result.pixelsWide == 1040 + 576 && result.pixelsHigh > 360)
        try png.write(to: album.appendingPathComponent("steps-tall.png"))
        print("PASS hidden editor, marked-text handoff, confirmed UTF16 range, one undo, tall PNG", result.pixelsWide, result.pixelsHigh)
        try checkShapePriority(open: open)
        try checkStepCrop(rect: rect, open: open, album: album)
        let pixels = CGRect(x: rect.minX * 2, y: (frame.height - rect.maxY) * 2, width: rect.width * 2, height: rect.height * 2)
        try checkStepOutput(image: try require(image.cropping(to: pixels), "crop"), folder: folder, album: album, open: open)
    }
}

private extension RegionCaptureController {
    var fixtureEditor: ScreenshotEditor? { editor }
}

extension RestoreSelectionSmoke {
    private static func checkShapePriority(open: () throws -> SelectionOverlayView) throws {
        let view = try open()
        let quick = try require(view.canvas, "A03 canvas")
        try click("tool.rectangle", in: view)
        try mark(quick, CGPoint(x: 80, y: 80), to: CGPoint(x: 520, y: 260))
        try click("tool.number", in: view)
        let first = CGPoint(x: 156, y: 80)
        try mark(quick, first)
        try send(53, to: quick)
        try mark(quick, CGPoint(x: 402, y: 80), to: CGPoint(x: 414, y: 90))
        try mark(quick, CGPoint(x: 92, y: 90), to: CGPoint(x: 52, y: 60))
        let document = try require(quick.document, "after shape editing")
        try check(document.markup.marks.count == 2 && document.markup.nextStepNumber == 2)
        try check(document.markup.marks.first?.rect == CGRect(x: 52, y: 60, width: 480, height: 210))
        try check(document.markup.marks.last?.step?.center == first)
        try mouse(quick, .leftMouseDown, at: first)
        try mouse(quick, .leftMouseDragged, at: .zero)
        try send(53, to: quick)
        try mouse(quick, .leftMouseUp, at: .zero)
        try check(quick.document?.markup.marks == document.markup.marks)
        try key(53, in: view)
        print("PASS A03, body tap places one step, drag moves, handle resizes, Escape discards late release")
    }

    private static func checkStepCrop(rect: CGRect, open: () throws -> SelectionOverlayView, album: URL) throws {
        let view = try open()
        let quick = try require(view.canvas, "crop canvas")
        let a = CGPoint(x: 80, y: 72)
        try mark(quick, a)
        try field(quick).insertText("First step", replacementRange: NSRange())
        try mark(quick, CGPoint(x: 580, y: 96))
        try mark(quick, CGPoint(x: 940, y: 134))
        try field(quick).insertText("Hidden step", replacementRange: NSRange())
        let full = CGPoint(x: rect.maxX, y: rect.midY)
        let small = CGPoint(x: rect.minX + 286, y: rect.midY)
        try drag(view, from: full, to: small)
        try check(quick.textInput == nil && quick.document?.markup.selected == nil)
        let crop = try require(quick.document, "small document")
        try check(crop.size == CGSize(width: 572, height: 360), "crop \(crop.size)")
        try check(crop.markup.nextStepNumber == 4 && !crop.markup.marks[1].hiddenByCrop(crop.size))
        try check(crop.markup.marks[2].hiddenByCrop(crop.size) && crop.markup.marks[2].step?.comment == "Hidden step")
        try drag(view, from: small, to: full)
        let expanded = try require(quick.document, "large document")
        try check(expanded.markup.marks == crop.markup.marks && !expanded.markup.marks[2].hiddenByCrop(expanded.size))
        try drag(view, from: full, to: small)
        try mark(quick, CGPoint(x: 380, y: 116))
        try check(quick.document?.markup.selectedStep?.step?.number == 4)
        try field(quick).insertText(" \n", replacementRange: NSRange())
        try check(try require(quick.stepBubble, "narrow bubble").frame.width < 216)
        try click("output.copy", in: view)
        let png = try require(board.data(forType: .png), "cropped copy")
        let output = try require(NSBitmapImageRep(data: png), "crop output")
        try check(output.pixelsWide == 572 + 576 && output.pixelsHigh == 360)
        try png.write(to: album.appendingPathComponent("steps-cropped.png"))
        print("PASS steps, resize commits draft, partial badge, hidden note, expand, recrop, next number and narrow input")
    }

    private static func checkStepOutput(image: CGImage, folder: URL, album: URL,
                                        open: () throws -> SelectionOverlayView) throws {
        let manager = FileManager.default
        let destination = folder.appendingPathComponent("steps-as.png")
        let rejected = folder.appendingPathComponent("file-not-directory")
        try Data([27]).write(to: rejected)
        defer {
            RestoreSavePanel.destination = nil
            try? manager.removeItem(at: rejected)
        }
        func compose(_ canvas: EditorCanvas) throws {
            let a = CGPoint(x: 80, y: 72)
            let b = CGPoint(x: 580, y: 96)
            try mark(canvas, a)
            try field(canvas).insertText("Select the number tool.", replacementRange: NSRange())
            try mark(canvas, b)
            try mark(canvas, CGPoint(x: 940, y: 140))
            try field(canvas).insertText("Add a note.\nClick Copy.\nCheck the original size and this instruction list.",
                                         replacementRange: NSRange())
            try mark(canvas, a, count: 2)
            let note = try field(canvas)
            note.insertText("\nClick the first step.", replacementRange: note.selectedRange())
            try check(canvas.dirtyText)
        }
        func filenames() throws -> Set<String> { Set(try manager.contentsOfDirectory(atPath: folder.path)) }
        func saved(since previous: Set<String>) throws -> Data {
            let files = try filenames().subtracting(previous)
            try check(files.count == 1)
            return try Data(contentsOf: folder.appendingPathComponent(try require(files.first, "saved file")))
        }
        let quick = try open()
        try compose(try require(quick.canvas, "quick copy"))
        try click("output.copy", in: quick)
        let expected = try require(board.data(forType: .png), "quick copy PNG")
        try expected.write(to: album.appendingPathComponent("steps-output.png"))
        let save = try open()
        try compose(try require(save.canvas, "quick save"))
        let before = try filenames()
        try click("output.save", in: save)
        try check(try saved(since: before) == expected)
        for consumer in ["output.copy", "output.save", "output.saveAs"] {
            let source = try EditorSource(sessionID: UUID(), image: image, scale: 2)
            let editor = ScreenshotEditor(source: source, directory: consumer == "output.saveAs" ? rejected : folder,
                                          clipboard: board, screen: nil)
            defer { editor.discard() }
            editor.bringForward()
            try editor.accept(sourceDismissed: true)
            let canvas = editor.stepCanvas
            let content = try require(canvas.window?.contentView, "direct editor")
            content.layoutSubtreeIfNeeded()
            let groups = content.subviews.compactMap { $0 as? ShotToolbar }
            try check(groups.count == 3, "editor tools, history and exports")
            let bar = groups[0], history = groups[1], outputs = groups[2]
            try button("tool.number", in: bar).performClick(nil)
            try compose(canvas)
            try check(bar.state.nextStep == 4 && !bar.state.canRedo)
            let previous = try filenames()
            if consumer == "output.saveAs" {
                let count = RestoreSavePanel.cancellations
                try button(consumer, in: outputs).performClick(nil)
                try check(try filenames() == previous)
                try check(RestoreSavePanel.cancellations == count + 1 && canvas.window?.firstResponder === canvas)
                try check(canvas.textInput == nil && canvas.document?.outputPNG() == expected)
                let priorFailures = failures
                try button("output.save", in: outputs).performClick(nil)
                try check(failures == priorFailures + 1 && canvas.document?.outputPNG() == expected)
                try check(try Data(contentsOf: rejected) == Data([27]))
                try button("undo", in: history).performClick(nil)
                try check(canvas.document?.outputPNG() != expected)
                try button("redo", in: history).performClick(nil)
                try check(canvas.document?.outputPNG() == expected)
                RestoreSavePanel.destination = destination
            }
            let count = board.changeCount
            try button(consumer, in: outputs).performClick(nil)
            if consumer == "output.copy" {
                try check(board.changeCount > count && board.data(forType: .png) == expected)
            } else {
                try check(try saved(since: previous) == expected)
            }
            try check(canvas.window?.isVisible != true)
        }
        print("PASS quick copy/save and direct editor copy/save/save-as identical, cancel and write failure undo/redo/retry")
    }
}
