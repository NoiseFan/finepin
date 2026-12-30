import AppKit
import ImageIO

// EditorCanvas may ask a parent overlay to paint the outer capture handles.
// Both test canvases stay detached. No screen or overlay host is linked.
final class SelectionOverlayView: NSView {
    func drawSelectionHandles(in rect: CGRect) { preconditionFailure("Unexpected overlay") }
}

@main
@MainActor
struct ShapeControlShowcase {
    static let board = NSPasteboard.withUniqueName()
    static let album = URL(fileURLWithPath: CommandLine.arguments[1])
    static let scratch = URL(fileURLWithPath: CommandLine.arguments[2])
    static let image = LakeScene(night: false, scale: 1).draw()
        .cropping(to: CGRect(x: 160, y: 140, width: 960, height: 520))!
    static let blue = ShapeStyle(rgb: ShapeStyle.palette[4], width: 8)
    static let thin = CGRect(x: 136, y: 82, width: 272, height: 240)
    static let thick = CGRect(x: 550, y: 158, width: 244, height: 216)

    static func main() throws {
        defer { board.releaseGlobally() }
        let quick = EditorCanvas(frame: CGRect(x: 0, y: 0, width: 480, height: 260))
        quick.embedded = true
        quick.document = EditorDocument(crop: image, scale: 2)
        quick.setStyle(ShapeStyle(width: 8))
        drag(quick, thin.origin, CGPoint(x: thin.maxX, y: thin.maxY))
        let initial = try snapshot(quick, "thin")
        quick.setStyle(blue)
        let switched = try snapshot(quick, "palette")
        precondition(initial != switched && quick.document!.markup.marks[0].style == ShapeStyle(width: 8))
        try verifyOutput(quick)

        quick.setStyle(ShapeStyle(width: 80))
        drag(quick, thick.origin, CGPoint(x: thick.maxX, y: thick.maxY))
        let source = try EditorSource(sessionID: UUID(), image: image, markup: quick.document!.markup, scale: 2)
        let editor = EditorCanvas(frame: CGRect(x: 0, y: 0, width: 520, height: 300))
        let handoff = try source.handoff(sourceDismissed: true, destinationFocused: true)
        editor.document = try EditorDocument(source: source, accepted: handoff)
        let selected = try snapshot(editor, "thick")
        let embedded = try snapshot(quick)
        precondition(selected == embedded)
        try verifyOutput(editor)

        var frames: [Data] = []
        for canvas in [quick, editor] {
            let isEditor = canvas === editor
            let original = canvas.document!.markup.marks
            let flipped = CGPoint(x: thick.maxX + 80, y: thick.maxY + 60)
            drag(canvas, thick.origin, flipped, cancel: true)
            let cancelled = try snapshot(canvas)
            precondition(cancelled == selected && canvas.document!.markup.marks == original)
            drag(canvas, thick.origin, flipped)
            precondition(canvas.document!.markup.marks[1].rect ==
                         CGRect(x: thick.maxX, y: thick.maxY, width: 80, height: 60))
            canvas.document!.undo()
            precondition(canvas.document!.markup.marks == original)
            canvas.document!.redo()
            precondition(canvas.document!.markup.marks[1].rect?.width == 80)
            canvas.deleteSelection()
            precondition(canvas.document!.markup.marks == [original[0]])

            canvas.select(.arrow)
            canvas.setStyle(ShapeStyle(width: 10))
            let start = CGPoint(x: 540, y: 290)
            let end = CGPoint(x: 688, y: 234)
            drag(canvas, start, end)
            let tip = CGPoint(x: 356, y: 382)
            drag(canvas, end, tip)
            let arrow = ArrowGeometry(start: start, end: tip, width: 10, imageWidth: 960)
            precondition(canvas.document!.markup.marks[1].geometry == .arrow(arrow))
            canvas.setStyle(blue)
            let axis = try snapshot(canvas, isEditor ? "arrow" : nil)
            try verifyOutput(canvas)

            canvas.select(.mosaic)
            drag(canvas, CGPoint(x: 476, y: 46), CGPoint(x: 762, y: 196))
            canvas.setStyle(ShapeStyle(width: 32))
            drag(canvas, CGPoint(x: 842, y: 266), CGPoint(x: 656, y: 146))
            drag(canvas, CGPoint(x: 552, y: 46), CGPoint(x: 552, y: 46))
            precondition(canvas.document!.markup.marks.count == 4 && canvas.document!.markup.selected == 2)
            let mosaic = try snapshot(canvas, isEditor ? nil : "mosaic")
            let output = try verifyOutput(canvas)
            if isEditor {
                precondition(frames == [axis, mosaic, output])
                try output.write(to: album.appendingPathComponent("output.png"))
            } else {
                frames = [axis, mosaic, output]
            }
            // Only the outermost point of this ring survives the left crop.
            let clipped = CGRect(x: -10, y: 180, width: 180, height: 100)
            canvas.document!.markup.commit(ShapeMark(rect: clipped, style: blue), replacing: nil)
            drag(canvas, CGPoint(x: 1, y: 180), CGPoint(x: 21, y: 200))
            precondition(canvas.document!.markup.marks.last?.rect == CGRect(x: 10, y: 200, width: 160, height: 80))
            print("PASS", isEditor ? "editor" : "quick actions",
                  "flip, cancel, undo, redo, arrow, mosaic, clipped rim, private copy, save and atomic save as")
        }
    }

    private static func drag(_ canvas: EditorCanvas, _ from: CGPoint, _ to: CGPoint, cancel: Bool = false) {
        func mouse(_ type: NSEvent.EventType, _ pixel: CGPoint) -> NSEvent {
            let viewport = canvas.viewport!
            let location = CGPoint(x: viewport.frame.minX + pixel.x * viewport.scale,
                                   y: viewport.frame.maxY - pixel.y * viewport.scale)
            return NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                      windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        canvas.mouseDown(with: mouse(.leftMouseDown, from))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, to))
        precondition(canvas.drawing)
        if cancel {
            canvas.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                  timestamp: 0, windowNumber: 0, context: nil, characters: "",
                                                  charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53)!)
        }
        canvas.mouseUp(with: mouse(.leftMouseUp, to))
        precondition(!canvas.drawing)
    }

    private static func snapshot(_ canvas: EditorCanvas, _ name: String? = nil) throws -> Data {
        precondition(canvas.window == nil && canvas.document!.markup.selected != nil)
        let target = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                               bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let frame = canvas.viewport!.frame
        target.scaleBy(x: 2, y: 2)
        target.translateBy(x: -frame.minX, y: -frame.minY)
        if canvas.embedded { target.draw(image, in: frame) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: target, flipped: false)
        canvas.draw(canvas.bounds)
        NSGraphicsContext.restoreGraphicsState()
        let png = ScreenshotFile.rasterOnlyPNG(target.makeImage()!.screenshotPNG()!)!
        if let name { try png.write(to: album.appendingPathComponent(name + ".png")) }
        return png
    }

    // Exercise the shared payload at all three sinks without activating either
    // desktop controller. Compare decoded pixels, not PNG metadata.
    @discardableResult
    private static func verifyOutput(_ canvas: EditorCanvas) throws -> Data {
        func pixels(_ data: Data) -> Data {
            let source = CGImageSourceCreateWithData(data as CFData, nil)!
            let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)!
            precondition(decoded.width == image.width && decoded.height == image.height)
            return decoded.dataProvider!.data! as Data
        }
        var plain = canvas.document!
        plain.markup.selected = nil
        let expected = pixels(plain.outputPNG()!)
        let visible = try snapshot(canvas)
        precondition(pixels(visible) != expected)
        board.clearContents()
        precondition(board.setData(canvas.document!.outputPNG()!, forType: .png))
        precondition(pixels(board.data(forType: .png)!) == expected)
        let url = try ScreenshotFile.saveNewPNG(canvas.document!.outputPNG()!, in: scratch)
        let data = try Data(contentsOf: url)
        precondition(pixels(data) == expected)
        let chosen = scratch.appendingPathComponent(UUID().uuidString + ".png")
        try canvas.document!.outputPNG()!.write(to: chosen, options: .atomic)
        let savedAs = try Data(contentsOf: chosen)
        precondition(pixels(savedAs) == expected)
        return data
    }
}
