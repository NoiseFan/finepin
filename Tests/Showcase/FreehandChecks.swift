import AppKit

extension LineSmoke {
    static func checkFreehand(quick: EditorCanvas, editor: EditorCanvas, scale: CGFloat, folder: URL,
                              mouse: (EditorCanvas, NSEvent.EventType, CGPoint, Bool) throws -> Void,
                              key: (EditorCanvas, Bool) throws -> Void,
                              output: (EditorCanvas) throws -> Data) throws {
        let image = try referenceImage(target: CGPoint(x: 395, y: 257))
        guard let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                            isARepeat: false, keyCode: 53) else { throw Failure(line: #line) }
        func reset(_ canvas: EditorCanvas, _ tool: ShotToolbarTool) throws {
            let padding: CGFloat = canvas.embedded ? 0 : 40
            canvas.setFrameSize(CGSize(width: 800 / scale + padding, height: 500 / scale + padding))
            canvas.document = EditorDocument(crop: image, scale: scale)
            canvas.toolActive = false
            canvas.select(tool)
            try check(canvas.selectedTool == tool && canvas.viewport?.scale == 1 / scale)
        }
        func draw(_ canvas: EditorCanvas, _ points: [CGPoint]) throws {
            guard let first = points.first, let last = points.last else { throw Failure(line: #line) }
            try mouse(canvas, .leftMouseDown, first, false)
            for sample in points.dropFirst() {
                try mouse(canvas, .leftMouseDragged, sample, true)
                try key(canvas, false)
            }
            try mouse(canvas, .leftMouseUp, last, false)
        }
        func save(_ data: Data, _ name: String) throws {
            guard let png = ScreenshotFile.rasterOnlyPNG(data) else { throw Failure(line: #line) }
            try png.write(to: folder.appendingPathComponent("freehand-" + name + ".png"))
        }

        let start = CGPoint(x: 94, y: 96)
        let other = CGPoint(x: 690, y: 61)
        let loop = [start, CGPoint(x: 98, y: 360), CGPoint(x: 630, y: 317), other, start]
        for canvas in [quick, editor] {
            for tool in [ShotToolbarTool.pen, .highlighter] {
                try reset(canvas, tool)
                let ink = tool == .pen ? ShapeStyle() : ShapeStyle(rgb: ShapeStyle.palette[2], width: 20)
                try check(canvas.currentStyle == ink)
                try draw(canvas, [start, start])
                try check(canvas.document?.canUndo == false)
                try mouse(canvas, .leftMouseDown, start, false)
                for point in loop.dropFirst() {
                    try mouse(canvas, .leftMouseDragged, point, false)
                    try key(canvas, true)
                }
                let live = try preview(canvas)
                try mouse(canvas, .leftMouseUp, start, false)
                guard let mark = canvas.document?.markup.marks.first, case .freehand(let stroke) = mark.geometry
                else { throw Failure(line: #line) }
                try check(stroke.points == loop && mark.style == ink && mark.handles.isEmpty)
                try check(try output(canvas) == live)
                try mouse(canvas, .leftMouseDown, start, false)
                try mouse(canvas, .leftMouseDragged, other, false)
                canvas.keyDown(with: escape)
                try mouse(canvas, .leftMouseUp, other, false)
                try check(canvas.document?.markup.marks == [mark] && !canvas.drawing)
                canvas.document?.undo()
                try mouse(canvas, .leftMouseDown, start, false)
                try mouse(canvas, .leftMouseDragged, other, false)
                canvas.keyDown(with: escape)
                try mouse(canvas, .leftMouseUp, other, false)
                try check(canvas.document?.canRedo == true && canvas.document?.canUndo == false)
                canvas.document?.redo()
                try check(try output(canvas) == live)
                print("PASS freehand click, Shift, loop, cancellation, late release, private Copy and file", tool,
                      canvas.embedded ? "Quick Actions" : "Editor", scale)
            }
        }

        try reset(quick, .pen)
        let curve = (0...64).map { i -> CGPoint in
            let angle = CGFloat(i) * .pi / 64
            return CGPoint(x: 211 - 115 * cos(angle), y: 260 + 118 * sin(angle))
        }
        try draw(quick, [start] + curve + [CGPoint(x: 326, y: 96)])
        quick.select(.highlighter)
        try draw(quick, [CGPoint(x: 423, y: 120), CGPoint(x: 694, y: 368),
                         CGPoint(x: 694, y: 120), CGPoint(x: 423, y: 368)])
        quick.setStyle(ShapeStyle(rgb: ShapeStyle.palette[4], width: 20))
        guard let doc = quick.document, let rgb = CGColorSpace(name: CGColorSpace.sRGB),
              let surface = CGContext(data: nil, width: 800, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              doc.draw(in: surface, selectionScale: 1 / scale),
              let selected = surface.makeImage()?.screenshotPNG(), let clean = doc.outputPNG()
        else { throw Failure(line: #line) }
        try check(doc.markup.marks.count == 2 && doc.markup.selected == 1 && selected != clean)
        try save(selected, "selected")
        try save(clean, "output")
        try draw(quick, [CGPoint(x: 97, y: 176), CGPoint(x: 127, y: 210)])
        quick.document?.undo()
        guard let markup = quick.document?.markup, markup.canRedo else { throw Failure(line: #line) }
        let source = try EditorSource(sessionID: UUID(), image: image, markup: markup, scale: scale)
        editor.document = try EditorDocument(source: source, accepted: source.handoff(sourceDismissed: true, destinationFocused: true))
        editor.document?.redo()
        try check(editor.document?.outputPNG() != clean && editor.currentStyle == quick.currentStyle)
        editor.document?.undo()
        try check(try output(editor) == clean)
        print("PASS freehand moving a pen with highlighter active, redo handoff and clean output", scale)
    }
}
