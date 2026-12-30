import AppKit

extension LineSmoke {
    static func checkEllipses(quick: EditorCanvas, editor: EditorCanvas, scale: CGFloat, folder: URL,
                              mouse: (EditorCanvas, NSEvent.EventType, CGPoint, Bool) throws -> Void,
                              key: (EditorCanvas, Bool) throws -> Void,
                              output: (EditorCanvas) throws -> Data) throws {
        let image = try referenceImage(target: CGPoint(x: 440, y: 194))
        let start = CGPoint(x: 88, y: 90)
        let pointer = CGPoint(x: 440, y: 194)
        let freeBox = CGRect(x: 88, y: 90, width: 352, height: 104)
        let circle = CGRect(x: 88, y: 90, width: 352, height: 352)
        let blue = ShapeStyle(rgb: ShapeStyle.palette[4], width: 8)
        func reset(_ canvas: EditorCanvas) throws {
            let padding: CGFloat = canvas.embedded ? 0 : 40
            canvas.setFrameSize(CGSize(width: 800 / scale + padding, height: 500 / scale + padding))
            canvas.document = EditorDocument(crop: image, scale: scale)
            canvas.toolActive = true
            canvas.setStyle(ShapeStyle(rgb: ShapeStyle.palette[3], width: 6))
            canvas.select(.circle)
            try check(canvas.selectedTool == .circle && canvas.currentStyle == ShapeStyle())
        }
        func save(_ data: Data, _ name: String) throws {
            guard let png = ScreenshotFile.rasterOnlyPNG(data) else { throw Failure(line: #line) }
            try png.write(to: folder.appendingPathComponent("ellipse-" + name + ".png"))
        }
        func draw(_ canvas: EditorCanvas, _ from: CGPoint, _ to: CGPoint, shift: Bool) throws {
            try mouse(canvas, .leftMouseDown, from, shift)
            try mouse(canvas, .leftMouseDragged, to, shift)
            try mouse(canvas, .leftMouseUp, to, shift)
        }
        for canvas in [quick, editor] {
            try reset(canvas)
            let center = CGPoint(x: 400, y: 250)
            for (dx, dy) in [(120, 0), (-120, 0), (0, 120), (0, -120), (120, 36), (-120, 36), (36, -120), (-36, -120)] {
                let point = CGPoint(x: 400 + dx, y: 250 + dy)
                try draw(canvas, center, point, shift: true)
                let box = CGRect(x: dx < 0 ? 280 : 400, y: dy < 0 ? 130 : 250, width: 120, height: 120)
                try check(canvas.document?.markup.marks == [ShapeMark(ellipse: box, style: ShapeStyle())])
                canvas.document?.undo()
                try check(canvas.document?.canUndo == false)
            }

            try mouse(canvas, .leftMouseDown, start, false)
            try mouse(canvas, .leftMouseDragged, pointer, false)
            let free = try preview(canvas)
            try key(canvas, true)
            let locked = try preview(canvas)
            try check(locked != free)
            try key(canvas, false)
            try check(try preview(canvas) == free)
            try key(canvas, true)
            try check(try preview(canvas) == locked)
            try mouse(canvas, .leftMouseUp, pointer, true)
            try key(canvas, false)
            try check(canvas.document?.markup.marks.first?.geometry == .ellipse(circle))
            try check(try output(canvas) == locked)
            canvas.document?.undo()

            try mouse(canvas, .leftMouseDown, start, true)
            try mouse(canvas, .leftMouseDragged, pointer, true)
            try key(canvas, false)
            try check(try preview(canvas) == free)
            try mouse(canvas, .leftMouseUp, pointer, false)
            try check(canvas.document?.markup.marks.first?.geometry == .ellipse(freeBox))
            try check(try output(canvas) == free)
            canvas.document?.undo()
            try mouse(canvas, .leftMouseDown, start, false)
            try mouse(canvas, .leftMouseDragged, center, false)
            try mouse(canvas, .leftMouseUp, pointer, true)
            try check(canvas.document?.outputPNG() == locked)
            canvas.document?.undo()
            try draw(canvas, start, start, shift: true)
            try mouse(canvas, .leftMouseDown, start, false)
            try mouse(canvas, .leftMouseDragged, pointer, false)
            try mouse(canvas, .leftMouseUp, start, true)
            try check(canvas.document?.canRedo == true && canvas.document?.canUndo == false)
            canvas.document?.redo()
            let corner = CGPoint(x: circle.maxX, y: circle.maxY)
            let flipped = CGPoint(x: 48, y: 240)
            try mouse(canvas, .leftMouseDown, corner, false)
            try mouse(canvas, .leftMouseDragged, flipped, false)
            let crossing = try preview(canvas)
            try key(canvas, true)
            try check(try preview(canvas) != crossing)
            try key(canvas, false)
            try check(try preview(canvas) == crossing)
            try mouse(canvas, .leftMouseUp, flipped, false)
            try check(canvas.document?.markup.marks.first?.geometry == .ellipse(CGRect(x: 48, y: 90, width: 40, height: 150)))
            canvas.document?.undo()
            try check(canvas.document?.outputPNG() == locked)

            try reset(canvas)
            try draw(canvas, .init(x: 730, y: 80), .init(x: 780, y: 330), shift: true)
            try check(canvas.document?.markup.marks.first?.geometry == .ellipse(CGRect(x: 730, y: 80, width: 250, height: 250)))
            let partial = try output(canvas)
            guard let frame = NSBitmapImageRep(data: partial) else { throw Failure(line: #line) }
            try check(frame.pixelsWide == 800 && frame.pixelsHigh == 500 && frame.samplesPerPixel == 4)
            var pixel = [Int](repeating: 0, count: 4)
            frame.getPixel(&pixel, atX: 730, y: 205)
            try check(pixel == [255, 74, 77, 255])
            if canvas === quick {
                try save(free, "free")
                try save(locked, "circle")
            }
            print("PASS ellipse axes and quadrants, stationary Shift, release order, empty gestures, flip and crop",
                  canvas.embedded ? "Quick Actions" : "Editor", scale)
        }
        try reset(quick)
        try draw(quick, start, pointer, shift: true)
        quick.setStyle(blue)
        quick.select(.rectangle)
        try check(quick.currentStyle == ShapeStyle(rgb: ShapeStyle.palette[3], width: 6))
        quick.select(.circle)
        try check(quick.currentStyle == blue)
        try draw(quick, CGPoint(x: 712, y: 380), CGPoint(x: 514, y: 136), shift: false)
        guard let both = quick.document, let clean = both.outputPNG(), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let preview = CGContext(data: nil, width: 800, height: 500, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              both.draw(in: preview, selectionScale: 1 / scale), let selected = preview.makeImage()?.screenshotPNG()
        else { throw Failure(line: #line) }
        try check(both.markup.marks.map(\.style) == [ShapeStyle(), blue] && both.markup.selected == 1)
        try save(selected, "selected")
        quick.document?.undo()
        guard let markup = quick.document?.markup else { throw Failure(line: #line) }
        let source = try EditorSource(sessionID: UUID(), image: image, markup: markup, scale: scale)
        let handoff = try source.handoff(sourceDismissed: true, destinationFocused: true)
        editor.document = try EditorDocument(source: source, accepted: handoff)
        editor.document?.redo()
        editor.setFrameSize(CGSize(width: 486, height: 260))
        editor.layout()
        try check(editor.selectedTool == .circle && editor.currentStyle == blue && editor.document?.markup.selected == 1)
        try check(try output(editor) == clean && clean != selected)
        try save(clean, "output")
        print("PASS ellipse session styles, handoff, redo, resize and clean PNG on private board and disk", scale)
    }
}
