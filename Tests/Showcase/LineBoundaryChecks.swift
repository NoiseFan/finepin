import AppKit

extension LineSmoke {
    // Render the real in-flight canvas into an original-size bitmap. The
    // overlay supplies the background separately for embedded canvases.
    private static func preview(_ canvas: EditorCanvas) throws -> Data {
        guard canvas.drawing, let viewport = canvas.viewport, let image = canvas.document?.image,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure(line: #line) }
        if canvas.embedded {
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        context.scaleBy(x: 1 / viewport.scale, y: 1 / viewport.scale)
        context.translateBy(x: -viewport.frame.minX, y: -viewport.frame.minY)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        canvas.draw(canvas.bounds)
        guard let png = context.makeImage()?.screenshotPNG() else { throw Failure(line: #line) }
        return png
    }

    static func checkEdges(_ canvas: EditorCanvas, image: CGImage, scale: CGFloat,
                           event: (NSEvent.EventType, EditorCanvas, CGPoint) throws -> NSEvent) throws {
        guard let crop = image.cropping(to: CGRect(x: 0, y: 0, width: 160, height: 100)),
              let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                            isARepeat: false, keyCode: 53) else { throw Failure(line: #line) }
        let padding: CGFloat = canvas.embedded ? 0 : 40
        canvas.setFrameSize(CGSize(width: 160 / scale + padding, height: 100 / scale + padding))
        let start = CGPoint(x: 40, y: 40)
        let inside = CGPoint(x: 108, y: 32)
        let examples: [(CGPoint, CGPoint)] = [
            (.init(x: 280, y: 80), .init(x: 160, y: 60)), (.init(x: -40, y: 80), .init(x: 0, y: 60)),
            (.init(x: 80, y: -40), .init(x: 60, y: 0)), (.init(x: 80, y: 160), .init(x: 60, y: 100)),
            (.init(x: 280, y: 160), .init(x: 160, y: 100)), (.init(x: -40, y: -40), .zero),
            (.init(x: 280, y: -40), .init(x: 160, y: 0)), (.init(x: -40, y: 160), .init(x: 0, y: 100))
        ]
        for tool in [AnnotationHandoff.Tool.line, .arrow] {
            canvas.document = EditorDocument(crop: crop, scale: scale)
            canvas.document?.markup.tool = tool
            try check(canvas.viewport?.scale == 1 / scale)
            for (pointer, expected) in examples {
                canvas.mouseDown(with: try event(.leftMouseDown, canvas, start))
                canvas.mouseDragged(with: try event(.leftMouseDragged, canvas, pointer))
                let live = try preview(canvas)
                canvas.mouseUp(with: try event(.leftMouseUp, canvas, pointer))
                guard let doc = canvas.document, let mark = doc.markup.marks.first else { throw Failure(line: #line) }
                try check(doc.markup.marks.count == 1 && mark.shaft == LineGeometry(start: start, end: expected))
                try check(doc.outputPNG() == live && doc.size == CGSize(width: 160, height: 100))
                let rim = CGPoint(x: min(159, max(1, expected.x)), y: min(99, max(1, expected.y)))
                try check(doc.markup.hit(at: rim, scale: 1 / scale, imageSize: doc.size) == .resize(0, .endpoint(.end)))
                canvas.document?.undo()
                canvas.mouseDown(with: try event(.leftMouseDown, canvas, start))
                canvas.mouseDragged(with: try event(.leftMouseDragged, canvas, pointer))
                canvas.keyDown(with: escape)
                canvas.mouseUp(with: try event(.leftMouseUp, canvas, inside))
                try check(!canvas.drawing && canvas.document?.canRedo == true && canvas.document?.canUndo == false)
                canvas.document?.redo()
                try check(canvas.document?.outputPNG() == live)
                canvas.document?.undo()
            }
            let outside = CGPoint(x: 280, y: 80)
            canvas.mouseDown(with: try event(.leftMouseDown, canvas, start))
            canvas.mouseDragged(with: try event(.leftMouseDragged, canvas, outside))
            canvas.mouseDragged(with: try event(.leftMouseDragged, canvas, inside))
            let returned = try preview(canvas)
            canvas.mouseUp(with: try event(.leftMouseUp, canvas, inside))
            try check(canvas.document?.markup.marks.first?.shaft?.end == inside && canvas.document?.outputPNG() == returned)
            canvas.document?.undo()
            canvas.mouseDown(with: try event(.leftMouseDown, canvas, start))
            canvas.mouseDragged(with: try event(.leftMouseDragged, canvas, inside))
            canvas.mouseUp(with: try event(.leftMouseUp, canvas, outside))
            try check(canvas.document?.markup.marks.first?.shaft?.end == CGPoint(x: 160, y: 60))
            // Editing an existing endpoint still follows the nearest clamped pointer.
            canvas.mouseDown(with: try event(.leftMouseDown, canvas, start))
            canvas.mouseUp(with: try event(.leftMouseUp, canvas, outside))
            try check(canvas.document?.markup.marks.first?.shaft?.start == CGPoint(x: 160, y: 80))
        }
        canvas.document = EditorDocument(crop: crop, scale: scale)
        canvas.mouseDown(with: try event(.leftMouseDown, canvas, start))
        canvas.mouseUp(with: try event(.leftMouseUp, canvas, CGPoint(x: 280, y: 80)))
        try check(canvas.document?.markup.marks.first?.rect == CGRect(x: 40, y: 40, width: 120, height: 40))
        print("PASS line and arrow edge clipping, exact preview PNG, return, final mouseUp and Escape",
              canvas.embedded ? "Quick Actions" : "Editor", scale)
    }
}
