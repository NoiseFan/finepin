import AppKit

extension LineSmoke {
    // The pale grid and fixed target are part of the synthetic source image.
    // The only ink that changes between previews comes from EditorCanvas.
    static func referenceImage(target: CGPoint) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: 800, height: 500, bitsPerComponent: 8,
                                bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure(line: #line) }
        c.setFillColor(ShapeStyle(rgb: 0xF8FAFD).color)
        c.fill(CGRect(x: 0, y: 0, width: 800, height: 500))
        c.setFillColor(ShapeStyle(rgb: 0xC9D4E1).color)
        for x in stride(from: 20, to: 800, by: 20) {
            for y in stride(from: 20, to: 500, by: 20) {
                c.fillEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
            }
        }
        c.setStrokeColor(ShapeStyle(rgb: 0xED7758).color)
        c.setLineWidth(2)
        c.strokeEllipse(in: CGRect(x: target.x - 9, y: 500 - target.y - 9, width: 18, height: 18))
        guard let image = c.makeImage() else { throw Failure(line: #line) }
        return image
    }

    static func checkAngles(quick: EditorCanvas, editor: EditorCanvas, scale: CGFloat, folder: URL,
                            output: (EditorCanvas) throws -> Data) throws {
        let start = CGPoint(x: 100, y: 100)
        let pointer = CGPoint(x: 600, y: 312)
        let reference = try referenceImage(target: pointer)
        let ink = ShapeStyle(rgb: 0x183C60, width: 4)
        func reset(_ canvas: EditorCanvas) {
            let padding: CGFloat = canvas.embedded ? 0 : 40
            canvas.setFrameSize(CGSize(width: 800 / scale + padding, height: 500 / scale + padding))
            canvas.document = EditorDocument(crop: reference, scale: scale)
            canvas.document?.markup.tool = .line
            canvas.toolActive = true
            canvas.setStyle(ink)
        }
        func save(_ data: Data, _ name: String) throws {
            guard let png = ScreenshotFile.rasterOnlyPNG(data) else { throw Failure(line: #line) }
            try png.write(to: folder.appendingPathComponent("angle-" + name + ".png"))
        }
        func key(_ canvas: EditorCanvas, _ shift: Bool) throws {
            guard let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero,
                                               modifierFlags: shift ? .shift : [], timestamp: 0, windowNumber: 0,
                                               context: nil, characters: "", charactersIgnoringModifiers: "",
                                               isARepeat: false, keyCode: 56) else { throw Failure(line: #line) }
            canvas.flagsChanged(with: event)
        }
        func mouse(_ canvas: EditorCanvas, _ type: NSEvent.EventType, _ point: CGPoint, _ shift: Bool) throws {
            guard let viewport = canvas.viewport else { throw Failure(line: #line) }
            let local = CGPoint(x: viewport.frame.minX + point.x * viewport.scale,
                                y: viewport.frame.maxY - point.y * viewport.scale)
            guard let e = NSEvent.mouseEvent(with: type, location: canvas.convert(local, to: nil),
                                             modifierFlags: shift ? .shift : [], timestamp: 0, windowNumber: 0,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            else { throw Failure(line: #line) }
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: e)
            case .leftMouseDragged: canvas.mouseDragged(with: e)
            case .leftMouseUp: canvas.mouseUp(with: e)
            default: throw Failure(line: #line)
            }
        }
        func draw(_ canvas: EditorCanvas, from a: CGPoint, to b: CGPoint, shift: Bool) throws {
            try mouse(canvas, .leftMouseDown, a, shift)
            try mouse(canvas, .leftMouseDragged, b, shift)
            try mouse(canvas, .leftMouseUp, b, shift)
        }
        for canvas in [quick, editor] {
            reset(canvas)
            let center = CGPoint(x: 400, y: 250)
            let samples: [(CGFloat, CGFloat)] = [(6, 0), (9, 15), (22, 15), (23, 30), (44, 45), (89, 90)]
            for x: CGFloat in [-1, 1] {
                for y: CGFloat in [-1, 1] {
                    for (input, expected) in samples {
                        let radians = input * .pi / 180
                        let raw = CGPoint(x: center.x + x * 220 * cos(radians), y: center.y + y * 220 * sin(radians))
                        try draw(canvas, from: center, to: raw, shift: true)
                        guard let end = canvas.document?.markup.marks.first?.shaft?.end else { throw Failure(line: #line) }
                        let dx = x * (end.x - center.x), dy = y * (end.y - center.y)
                        try check(abs(atan2(dy, dx) * 180 / .pi - expected) < 0.000001)
                        try check(abs(hypot(dx, dy) - 220) < 0.000001)
                        canvas.document?.undo()
                    }
                }
            }
            try mouse(canvas, .leftMouseDown, start, false)
            try mouse(canvas, .leftMouseDragged, pointer, false)
            let free = try preview(canvas)
            try key(canvas, true)
            let snapped = try preview(canvas)
            try check(free != snapped)
            try key(canvas, false)
            try check(try preview(canvas) == free)
            try key(canvas, true)
            try check(try preview(canvas) == snapped)
            try mouse(canvas, .leftMouseUp, pointer, true)
            let first = try output(canvas)
            try check(first == snapped)
            guard let line = canvas.document?.markup.marks.first?.shaft else { throw Failure(line: #line) }
            let length = hypot(pointer.x - start.x, pointer.y - start.y)
            try check(line.start == start && abs(line.end.x - start.x - length * sqrt(3.0) / 2) < 0.000001)
            try check(abs(line.end.y - start.y - length / 2) < 0.000001)
            if canvas === quick {
                try save(free, "free")
                try save(snapped, "snapped")
            }
            let left = CGPoint(x: 700, y: 180)
            let tip = CGPoint(x: 460, y: 78)
            try mouse(canvas, .leftMouseDown, left, true)
            try mouse(canvas, .leftMouseDragged, tip, true)
            try key(canvas, false)
            let released = try preview(canvas)
            try mouse(canvas, .leftMouseUp, tip, false)
            try key(canvas, true)
            try key(canvas, false)
            try check(canvas.document?.markup.marks.last?.shaft == LineGeometry(start: left, end: tip))
            try check(try output(canvas) == released)
            canvas.document?.undo()
            try check(canvas.document?.outputPNG() == first)
            try mouse(canvas, .leftMouseDown, left, true)
            try mouse(canvas, .leftMouseUp, left, true)
            try mouse(canvas, .leftMouseDown, left, true)
            try mouse(canvas, .leftMouseDragged, tip, true)
            try mouse(canvas, .leftMouseUp, left, true)
            try check(canvas.document?.canRedo == true && canvas.document?.markup.marks.count == 1)
            canvas.document?.redo()
            try check(canvas.document?.outputPNG() == released)

            reset(canvas)
            let near = CGPoint(x: 730, y: 180)
            let beyond = CGPoint(x: 980, y: 286)
            try mouse(canvas, .leftMouseDown, near, true)
            try mouse(canvas, .leftMouseDragged, beyond, true)
            let clipped = try preview(canvas)
            try key(canvas, false)
            try check(try preview(canvas) != clipped)
            try key(canvas, true)
            try check(try preview(canvas) == clipped)
            try mouse(canvas, .leftMouseUp, beyond, true)
            guard let end = canvas.document?.markup.marks.first?.shaft?.end else { throw Failure(line: #line) }
            try check(end.x == 800 && abs(end.y - near.y - 70 / sqrt(3.0)) < 0.000001)
            try check(try output(canvas) == clipped)
            try draw(canvas, from: start, to: pointer, shift: false)
            try check(canvas.document?.markup.marks.last?.shaft?.end == pointer)
            canvas.select(.rectangle)
            try draw(canvas, from: left, to: .init(x: 680, y: 235), shift: true)
            try check(canvas.document?.markup.marks.last?.rect?.size == CGSize(width: 55, height: 55))

            // The release event can change both the modifier and location.
            reset(canvas)
            try mouse(canvas, .leftMouseDown, start, false)
            try mouse(canvas, .leftMouseDragged, beyond, false)
            try mouse(canvas, .leftMouseUp, pointer, true)
            try check(canvas.document?.outputPNG() == snapped)
            canvas.document?.undo()
            try mouse(canvas, .leftMouseDown, start, true)
            try mouse(canvas, .leftMouseDragged, beyond, true)
            try mouse(canvas, .leftMouseUp, pointer, false)
            try check(canvas.document?.outputPNG() == free)
            print("PASS 24 mirrored directions, Shift changes, release coordinates, empty gestures, crop and square",
                  canvas.embedded ? "Quick Actions" : "Editor", scale)
        }

        reset(quick)
        try draw(quick, from: start, to: .init(x: 380, y: 365), shift: true)
        try draw(quick, from: .init(x: 330, y: 160), to: pointer, shift: true)
        let both = try output(quick)
        quick.document?.undo()
        guard let doc = quick.document else { throw Failure(line: #line) }
        let source = try EditorSource(sessionID: UUID(), image: doc.image, markup: doc.markup, scale: scale)
        editor.document = try EditorDocument(source: source, accepted: source.handoff(sourceDismissed: true, destinationFocused: true))
        try check(editor.document?.markup.marks.count == 1 && editor.document?.canRedo == true)
        editor.document?.redo()
        editor.setFrameSize(CGSize(width: 486, height: 260))
        editor.layout()
        guard let first = editor.document?.markup.marks.first?.shaft,
              let second = editor.document?.markup.marks.last?.shaft else { throw Failure(line: #line) }
        try check(abs(first.end.x - first.start.x - (first.end.y - first.start.y)) < 0.000001)
        try check(abs(second.end.x - second.start.x - sqrt(3.0) * (second.end.y - second.start.y)) < 0.000001)
        try check(try output(editor) == both)
        try save(both, "handoff")
        print("PASS two snapped strokes, editor redo, resize, original PNG and private pasteboard", scale)
        try checkEllipses(quick: quick, editor: editor, scale: scale, folder: folder,
                          mouse: mouse, key: key, output: output)
        try checkFreehand(quick: quick, editor: editor, scale: scale, folder: folder,
                          mouse: mouse, key: key, output: output)
    }
}
