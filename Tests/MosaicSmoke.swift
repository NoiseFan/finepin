import AppKit
import ImageIO

extension RegionToolbarSmoke {
    static func mosaicButton(_ view: NSView) throws -> NSButton {
        let label = String(localized: "toolbar.tool.mosaic")
        guard let toolbar = view.subviews.compactMap({ $0 as? ShotToolbar }).first,
              let button = toolbar.subviews.first(where: { $0.accessibilityIdentifier() == "tool.mosaic" }) as? NSButton,
              button.image != nil, button.toolTip == label, button.accessibilityLabel() == label,
              label != "toolbar.tool.mosaic" else { throw Failure("mosaic button missing name or image") }
        return button
    }

    static func mosaicControls(_ canvas: EditorCanvas) throws -> NSView {
        guard let host = canvas.superview,
              let controls = host.subviews.compactMap({ $0 as? ShapeStyleControls }).first,
              !controls.isHidden, controls.subviews.compactMap({ $0 as? NSButton }).allSatisfy(\.isHidden),
              let width = controls.subviews.first(where: { $0.accessibilityIdentifier() == "mosaic.width" }),
              width.accessibilityLabel() == String(localized: "mosaic.size"),
              canvas.selectedTool == .mosaic, try mosaicButton(host).accessibilityValue() != nil else {
            throw Failure("mosaic controls visible palette or wrong selected state")
        }
        return width
    }

    static func checkMosaicPNG(_ data: Data, image: CGImage, crop: CGRect, layers: [(CGRect, Int)]) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1, let result = CGImageSourceCreateImageAtIndex(source, 0, nil),
              result.width == Int(crop.width), result.height == Int(crop.height),
              data.prefix(8) == Data([137, 80, 78, 71, 13, 10, 26, 10]) else {
            throw Failure("wrong mosaic PNG envelope")
        }
        var cursor = 8
        var chunks = Set<String>()
        while cursor + 12 <= data.count {
            let length = data[cursor..<cursor+4].reduce(0) { $0 * 256 + Int($1) }
            chunks.insert(String(decoding: data[cursor+4..<cursor+8], as: UTF8.self))
            cursor += length + 12
        }
        guard cursor == data.count, chunks.isSubset(of: ["IHDR", "IDAT", "IEND", "iCCP", "sRGB", "gAMA", "cHRM", "pHYs"]) else {
            throw Failure("unexpected private metadata or hidden layers \(chunks)")
        }
        let expected = MosaicReference.expected(image, crop: crop, layers: layers)
        let pixels = MosaicReference.pixels(result)
        let difference = MosaicReference.differences(pixels, expected)
        guard difference == 0, !layers.isEmpty,
              MosaicReference.differences(pixels, MosaicReference.expected(image, crop: crop, layers: [])) > 100 else {
            throw Failure("mosaic PNG differs by \(difference) pixels or did not obscure source")
        }
        print("PASS flat PNG \(pixels.count) pixels match independent native filter and CPU oracle, chunks=\(chunks.sorted())")
    }

    static func mosaicSaveAs(_ folder: URL, window: NSWindow, name: String) throws -> Data {
        _ = try saveSheet()
        let url = folder.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw Failure("unexpected existing output") }
        fputs("Use Shift-Cmd-G and confirm Save As to \(url.path) within 120s.\n", stderr)
        try wait("new mosaic Save As output", timeout: 120) { !window.isVisible && FileManager.default.fileExists(atPath: url.path) }
        return try Data(contentsOf: url)
    }

    static func exerciseMosaic(_ controller: RegionCaptureController, board: NSPasteboard, folder: URL,
                               interactive: Bool) throws {
        let image = MosaicReference.pattern(640, 420)
        if interactive { try interactiveMosaic(controller, board: board, image: image) }
        try hiddenTextStyle(image)
        for key: UInt16 in [51, 117] { try hiddenDelete(controller, image: image, board: board, key: key) }
        try mosaicGestures(controller, board: board, image: image)
        try mosaicWindow(controller, board: board)
        for editor in [false, true] {
            for action in ["copy", "save", "saveAs"] {
                let view = try selectedOverlay(controller, fixture: image)
                let crop = view.selectedPixels!
                try mosaicButton(view).performClick(nil)
                view.layoutSubtreeIfNeeded()
                var canvas = view.canvas!
                guard canvas.document?.markup.style.width == 16 else { throw Failure("session style leaked") }
                if editor && action != "save" {
                    try controls(view)[1].performClick(nil)
                    canvas = try focusedCanvas()
                }
                let size = try mosaicControls(canvas)
                if editor && action != "save" {
                    guard let slider = size as? NSSlider, slider.minValue == 4, slider.maxValue == 64,
                          slider.doubleValue == 16 else { throw Failure("wrong mosaic slider") }
                    try verifySliderDrag(slider, canvas: canvas)
                    for value in [4, 17, 64, 16] {
                        slider.doubleValue = Double(value)
                        slider.sendAction(slider.action, to: slider.target)
                        guard canvas.document?.markup.style.width == value else { throw Failure("slider did not update") }
                    }
                }
                try draw(canvas, from: CGPoint(x: 145, y: 112), to: CGPoint(x: 32, y: 20))
                guard let mark = canvas.document?.markup.marks.first, case .mosaic(let rect) = mark.geometry,
                      mark.style.width == 16, abs(rect.minX - 32) <= 1, abs(rect.minY - 20) <= 1,
                      abs(rect.maxX - 145) <= 1, abs(rect.maxY - 112) <= 1 else {
                    throw Failure("reverse mosaic geometry")
                }
                if editor && action == "save" {
                    try controls(view)[1].performClick(nil)
                    canvas = try focusedCanvas()
                }
                let buttons = try editor ? editorButtons(canvas) : controls(view)
                let window = canvas.window!
                let data: Data
                let old = Set(try files(in: folder))
                switch action {
                case "copy":
                    try capturePreview(canvas.superview!, key: editor ? "FINEPIN_MOSAIC_EDITOR_PREVIEW" : "FINEPIN_MOSAIC_PREVIEW")
                    data = try freshCopy(on: board, from: window) { buttons[editor ? 5 : 4].performClick(nil) }
                case "save":
                    buttons[editor ? 3 : 2].performClick(nil)
                    let created = Set(try files(in: folder)).subtracting(old)
                    guard !window.isVisible, created.count == 1, let url = created.first else { throw Failure("no mosaic file") }
                    data = try Data(contentsOf: url)
                default:
                    buttons[editor ? 4 : 3].performClick(nil)
                    let panel = try saveSheet()
                    panel.cancel(nil)
                    try wait("cancel mosaic save") { window.attachedSheet == nil }
                    guard canvas.document?.markup.marks == [mark] else { throw Failure("cancel erased mosaic") }
                    if !interactive {
                        buttons[editor ? 2 : 0].performClick(nil)
                        print("PASS mosaic Save As cancellation, SKIP confirmation without FINEPIN_CONFIRM_MOSAIC")
                        continue
                    }
                    buttons[editor ? 4 : 3].performClick(nil)
                    data = try mosaicSaveAs(folder, window: window, name: "Mosaic-\(editor).png")
                }
                try checkMosaicPNG(data, image: image, crop: crop, layers: [(rect.offsetBy(dx: crop.minX, dy: crop.minY), 16)])
                for url in Set(try files(in: folder)).subtracting(old) { try FileManager.default.removeItem(at: url) }
                print("PASS mosaic \(editor ? "editor" : "region") \(action)")
            }
            try mosaicFailure(controller, image: image, board: board, folder: folder, editor: editor)
        }
    }
}

extension RegionToolbarSmoke {
    static func mosaicWindow(_ controller: RegionCaptureController, board: NSPasteboard) throws {
        let view = try selectedOverlay(controller, select: false)
        let image = MosaicReference.pattern(128, 80, transparent: true)
        guard let targetPanel = view.window else { throw Failure("missing target panel") }
        controller.presentWindowPreview(image, outputScale: 2, on: view.displayID)
        guard let fixed = targetPanel.contentView as? WindowActionsView,
              fixed.canvas.performKeyEquivalent(with: command(31, on: targetPanel)) else {
            throw Failure("window editor command was not handled")
        }
        let editor = try focusedCanvas()
        try mosaicButton(editor.superview!).performClick(nil)
        try draw(editor, from: CGPoint(x: 90, y: 32), to: .zero)
        guard let doc = editor.document, doc.scale == 2, doc.offset == .zero,
              let mark = doc.markup.marks.first, case .mosaic(let rect) = mark.geometry,
              rect.contains(CGPoint(x: 1, y: 1)) else { throw Failure("window mosaic geometry") }
        let data = try freshCopy(on: board, from: editor.window) { try editorButtons(editor)[5].performClick(nil) }
        try checkMosaicPNG(data, image: image, crop: CGRect(origin: .zero, size: doc.size), layers: [(rect, 16)])
        print("PASS Cmd+O 2x transparent window mosaic, full size and replacement alpha")
    }

    static func verifySliderDrag(_ slider: NSSlider, canvas: EditorCanvas) throws {
        guard let window = slider.window, let cell = slider.cell as? NSSliderCell else { throw Failure("slider") }
        let knob = cell.knobRect(flipped: slider.isFlipped)
        func event(_ kind: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
            let point = slider.convert(CGPoint(x: x, y: knob.midY), to: nil)
            return NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        slider.mouseDragged(with: event(.leftMouseDragged, 0))
        guard canvas.document?.markup.style.width == 16 else { throw Failure("drag without down changed size") }
        slider.mouseDown(with: event(.leftMouseDown, knob.midX))
        slider.mouseDragged(with: event(.leftMouseDragged, slider.bounds.maxX + 20))
        guard canvas.document?.markup.style.width == 64 else { throw Failure("missing live right drag") }
        slider.mouseDragged(with: event(.leftMouseDragged, -10))
        guard canvas.document?.markup.style.width == 4 else { throw Failure("missing live left drag") }
        slider.mouseUp(with: event(.leftMouseUp, -10))
        slider.mouseDragged(with: event(.leftMouseDragged, slider.bounds.maxX))
        guard canvas.document?.markup.style.width == 4 else { throw Failure("mouse-up did not finish drag") }
    }

    static func mosaicFailure(_ controller: RegionCaptureController, image: CGImage, board: NSPasteboard,
                              folder: URL, editor: Bool) throws {
        let view = try selectedOverlay(controller, fixture: image)
        let crop = view.selectedPixels!
        try mosaicButton(view).performClick(nil)
        view.layoutSubtreeIfNeeded()
        if editor { try controls(view)[1].performClick(nil) }
        let canvas = try editor ? focusedCanvas() : view.canvas!
        let buttons = try editor ? editorButtons(canvas) : controls(view)
        let mark = ShapeMark(mosaic: CGRect(x: 24, y: 36, width: 130, height: 82), block: 16)
        var fail = true
        let source = MosaicSource(image: image, capacity: 0) { image, size in
            fail ? nil : MosaicSource.sample(image, block: size)
        }
        var doc = EditorDocument(crop: canvas.document!.image, mosaic: source, offset: crop.origin)
        doc.markup.tool = .mosaic
        doc.markup.commit(mark, replacing: nil)
        canvas.document = doc
        let window = canvas.window!
        let sentinel = UUID().uuidString
        board.clearContents()
        guard board.setString(sentinel, forType: .string) else { throw Failure("failure sentinel") }
        let count = board.changeCount
        let before = Set(try files(in: folder))
        for action in ["output.save", "output.saveAs"] {
            guard let button = buttons.first(where: { $0.accessibilityIdentifier() == action }) else {
                throw Failure("missing file action")
            }
            button.performClick(nil)
            try wait("mosaic file render failure") { window.attachedSheet?.isVisible == true }
            guard let alert = window.attachedSheet, !(alert is NSSavePanel), window.isVisible,
                  try Set(files(in: folder)) == before, canvas.document?.markup.marks == [mark] else {
                throw Failure("failed mosaic reached the file destination")
            }
            fail = false
            alert.defaultButtonCell?.performClick(nil)
            let retry = try saveSheet()
            retry.cancel(nil)
            try wait("mosaic file retry cancelled") { window.attachedSheet == nil && window.firstResponder === canvas }
            guard try Set(files(in: folder)) == before, canvas.document?.markup.marks == [mark],
                  board.changeCount == count else { throw Failure("file retry published or lost mask") }
            fail = true
            print("PASS \(editor ? "editor" : "region") \(action) failed render blocked before writing, retry cancelled")
        }
        buttons[editor ? 5 : 4].performClick(nil)
        try wait("mosaic output failure") { window.attachedSheet?.isVisible == true }
        guard board.changeCount == count, board.string(forType: .string) == sentinel, board.data(forType: .png) == nil,
              window.isVisible, canvas.document?.markup.marks == [mark] else { throw Failure("failed mosaic published") }
        fail = false
        window.attachedSheet?.defaultButtonCell?.performClick(nil)
        try wait("mosaic retry") { !window.isVisible && board.changeCount > count }
        guard let data = board.data(forType: .png) else { throw Failure("missing retry PNG") }
        let rect = CGRect(x: crop.minX + 24, y: crop.minY + 36, width: 130, height: 82)
        try checkMosaicPNG(data, image: image, crop: crop, layers: [(rect, 16)])
        print("PASS \(editor ? "editor" : "region") failed mosaic did not publish, retry retained history")
    }

    static func mosaicGestures(_ controller: RegionCaptureController, board: NSPasteboard, image: CGImage) throws {
        let view = try selectedOverlay(controller, fixture: image)
        let original = view.selection!
        let pixels = view.selectedPixels!
        try mosaicButton(view).performClick(nil)
        view.layoutSubtreeIfNeeded()
        let canvas = view.canvas!
        let dial = try mosaicControls(canvas)
        let window = view.window!
        func event(_ kind: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: kind, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        for (dx, dy, size) in [(8, 0, 18), (0, -8, 18), (-8, 0, 14), (0, 8, 14), (500, 0, 64), (-150, 0, 4), (16, -16, 24)] {
            canvas.setStyle(ShapeStyle(width: 16))
            let start = view.convert(CGPoint(x: 30, y: 30), from: dial)
            let end = CGPoint(x: start.x + CGFloat(dx), y: start.y + CGFloat(dy))
            dial.mouseDown(with: event(.leftMouseDown, start))
            dial.mouseDragged(with: event(.leftMouseDragged, end))
            dial.mouseUp(with: event(.leftMouseUp, end))
            guard canvas.document?.markup.style.width == size, view.selection == original else { throw Failure("dial") }
        }
        func adjust(_ point: CGPoint, to end: CGPoint) throws {
            guard view.hitTest(point) === view else { throw Failure("selection handle lost hit \(point)") }
            view.mouseDown(with: event(.leftMouseDown, point))
            view.mouseDragged(with: event(.leftMouseDragged, end))
            view.mouseUp(with: event(.leftMouseUp, end))
            view.layoutSubtreeIfNeeded()
        }
        for tool in [ShotToolbarTool.rectangle, .mosaic] {
            canvas.select(tool)
            for (x, y) in [(1,1), (1,-1), (-1,1), (-1,-1)] {
                let anchor = CGPoint(x: x == 1 ? original.minX : original.maxX, y: y == 1 ? original.minY : original.maxY)
                let start = CGPoint(x: anchor.x + CGFloat(x * 2), y: anchor.y + CGFloat(y * 2))
                let end = CGPoint(x: start.x + CGFloat(x * 30), y: start.y + CGFloat(y * 30))
                try adjust(start, to: end)
                guard view.selection?.width == original.width - 30, view.selection?.height == original.height - 30,
                      canvas.document!.markup.marks.isEmpty else { throw Failure("corner created a mark") }
                try adjust(end, to: start)
                guard view.selection == original else { throw Failure("corner restore") }
            }
        }
        guard canvas.selectedTool == .mosaic, canvas.document?.markup.style.width == 24 else { throw Failure("tool switch") }
        let start = CGPoint(x: original.minX + 28, y: original.maxY - 24)
        guard view.hitTest(start) === canvas else { throw Failure("interior gesture intercepted") }
        try draw(canvas, from: CGPoint(x: 28, y: 24), to: CGPoint(x: 170, y: 99))
        try draw(canvas, from: CGPoint(x: 220, y: 92), to: CGPoint(x: 290, y: 175))
        let marks = canvas.document!.markup.marks
        guard marks.count == 2, marks[1].rect?.maxX == pixels.width, marks[1].rect?.maxY == pixels.height,
              view.hitTest(CGPoint(x: original.maxX - 2, y: original.minY + 2)) === canvas else {
            throw Failure("clipped annotation handle lost priority")
        }
        canvas.onAction?(.undo)
        canvas.select(.mosaic)
        let edge = CGPoint(x: original.minX, y: original.midY)
        try adjust(edge, to: CGPoint(x: edge.x + 5, y: edge.y))
        guard view.selectedPixels?.minX == pixels.minX + 5, canvas.document?.canRedo == true else {
            throw Failure("5px crop lost redo")
        }
        try adjust(CGPoint(x: edge.x + 5, y: edge.y), to: edge)
        let move = CGPoint(x: original.maxX - 12, y: original.midY)
        try adjust(move, to: CGPoint(x: move.x + 5, y: move.y))
        guard view.selectedPixels == pixels.offsetBy(dx: 5, dy: 0) else { throw Failure("move crop") }
        try controls(view)[1].performClick(nil)
        let editor = try focusedCanvas()
        try editorButtons(editor)[1].performClick(nil)
        guard editor.document?.markup.marks == marks.map({ $0.offset(by: CGSize(width: -5, height: 0)) }),
              let slider = try mosaicControls(editor) as? NSSlider, slider.doubleValue == 24 else {
            throw Failure("adjusted selection handoff or slider lost")
        }
        let data = try freshCopy(on: board, from: editor.window) { try editorButtons(editor)[5].performClick(nil) }
        let layers = marks.map { ($0.rect!.offsetBy(dx: pixels.minX, dy: pixels.minY), 24) }
        try checkMosaicPNG(data, image: image, crop: pixels.offsetBy(dx: 5, dy: 0), layers: layers)
        print("PASS four corners +2pt, marked handle priority, dial limits, 5px move/resize, redo and editor handoff")
    }

    static func interactiveMosaic(_ controller: RegionCaptureController, board: NSPasteboard, image: CGImage) throws {
        let view = try selectedOverlay(controller, fixture: image)
        let crop = view.selectedPixels!
        fputs("Choose Mosaic, draw inside the selection, increase the dial, open in editor.\n", stderr)
        try wait("interactive quick actions", timeout: 120) { view.window?.isVisible != true }
        let editor = try focusedCanvas()
        guard editor.selectedTool == .mosaic, let document = editor.document, document.markup.marks.count == 1,
              document.markup.marks.first?.style.width == 16, document.markup.style.width > 16 else {
            throw Failure("interactive handoff")
        }
        let before = board.changeCount
        fputs("Decrease slider, draw a second mosaic, then Copy.\n", stderr)
        try wait("interactive editor", timeout: 120) { editor.window?.isVisible != true && board.changeCount > before }
        guard let marks = editor.document?.markup.marks, marks.count == 2,
              marks.first == document.markup.marks.first, marks[1].style.width < document.markup.style.width,
              marks.allSatisfy({ if case .mosaic = $0.geometry { true } else { false } }),
              let data = board.data(forType: .png) else { throw Failure("interactive editor second stroke") }
        let layers = marks.map { ($0.rect!.offsetBy(dx: crop.minX, dy: crop.minY), $0.style.width) }
        try checkMosaicPNG(data, image: image, crop: crop, layers: layers)
        print("PASS interactive mosaic region 16 -> \(document.markup.style.width) editor \(marks[1].style.width) and private copy")
    }
}

extension RegionToolbarSmoke {
    static func hiddenTextStyle(_ image: CGImage) throws {
        // A retained payload may reference an object outside the receiving
        // crop. Reject the selection while preserving both history branches.
        let text = TextAnnotation(id: UUID(), origin: CGPoint(x: -150, y: 8), content: "A", scale: 1)
        var markup = ShapeMarkup()
        markup.tool = .text
        let original = ShapeMark(text: text, style: ShapeStyle(width: 16))
        markup.commit(original, replacing: nil)
        markup.commit(ShapeMark(text: text, style: ShapeStyle(width: 32)), replacing: 0)
        markup.undo()
        guard markup.selected == 0 else { throw Failure("need a stale selection") }
        let source = try EditorSource(sessionID: UUID(), image: image,
                                      selection: CGRect(x: 192, y: 138, width: 256, height: 144), markup: markup)
        let handoff = try source.handoff(sourceDismissed: true, destinationFocused: true)
        let canvas = EditorCanvas()
        canvas.document = try EditorDocument(source: source, accepted: handoff)
        guard canvas.document?.markup.selected == nil else { throw Failure("stale text selection accepted") }
        canvas.document?.markup = markup
        canvas.setStyle(ShapeStyle(width: 48))
        guard canvas.document?.markup.selected == nil, canvas.document?.markup.marks == [original],
              canvas.document?.canRedo == true else { throw Failure("style changed hidden text or cleared redo") }
        print("PASS hidden text handoff and staged assignment rejected stale selection, styling preserved redo")
    }

    static func hiddenDelete(_ controller: RegionCaptureController, image: CGImage, board: NSPasteboard,
                             key: UInt16) throws {
        let view = try selectedOverlay(controller, fixture: image)
        let crop = view.selectedPixels!
        try mosaicButton(view).performClick(nil)
        view.layoutSubtreeIfNeeded()
        let canvas = view.canvas!
        let window = view.window!
        let mask = CGRect(x: 24, y: 28, width: 44, height: 64)
        try draw(canvas, from: mask.origin, to: CGPoint(x: mask.maxX, y: mask.maxY))
        try draw(canvas, from: CGPoint(x: 24, y: 42), to: CGPoint(x: 34, y: 48))
        canvas.onAction?(.undo)
        guard canvas.document?.markup.selected == 0, canvas.document?.canRedo == true else {
            throw Failure("need a selected mask and an existing redo branch")
        }
        func resize(dx: CGFloat) throws {
            let selection = view.selection!
            let start = CGPoint(x: selection.minX, y: selection.midY)
            let end = CGPoint(x: start.x + dx, y: start.y)
            func mouse(_ kind: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: kind, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            guard view.hitTest(start) === view else { throw Failure("crop handle unreachable") }
            view.mouseDown(with: mouse(.leftMouseDown, start))
            view.mouseDragged(with: mouse(.leftMouseDragged, end))
            view.mouseUp(with: mouse(.leftMouseUp, end))
            view.layoutSubtreeIfNeeded()
        }
        func delete() {
            let glyph = key == 51 ? "\u{7f}" : "\u{f728}"
            canvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: key == 51 ? [] : .function,
                                                  timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: glyph,
                                                  charactersIgnoringModifiers: glyph, isARepeat: false, keyCode: key)!)
        }
        try resize(dx: 96)
        guard view.selectedPixels?.minX == crop.minX + 96, window.firstResponder === canvas else {
            throw Failure("selection did not shrink")
        }
        delete()
        try resize(dx: -96)
        guard let doc = canvas.document, doc.markup.marks == [ShapeMark(mosaic: mask, block: 16)],
              doc.markup.selected == nil, try doc.markup.history().undoCount == 1,
              try doc.markup.history().redoCount == 1, view.selectedPixels == crop else {
            throw Failure("key \(key) changed hidden mask or cleared redo")
        }
        canvas.onAction?(.redo)
        delete()
        guard canvas.document?.markup.marks.isEmpty == true else { throw Failure("visible deletion failed") }
        canvas.onAction?(.undo)
        canvas.onAction?(.undo)
        let data = try freshCopy(on: board, from: window) { try controls(view)[4].performClick(nil) }
        try checkMosaicPNG(data, image: image, crop: crop, layers: [(mask.offsetBy(dx: crop.minX, dy: crop.minY), 16)])
        print("PASS key \(key) preserved hidden mosaic, undo/redo and pixels after expansion, visible deletion worked")
    }
}
