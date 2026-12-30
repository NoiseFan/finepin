import AppKit

/// Render only generated pixels and windowless controls, with no application
/// or event loop. The visible slice comes from the editor's scroll view.
@main
@MainActor
enum LongImageAlbum {
    static func main() throws {
        let input = try EditorSource(sessionID: UUID(), image: journal(), scale: 2)
        let handoff = try input.handoff(sourceDismissed: true, destinationFocused: true)
        var document = try EditorDocument(source: input, accepted: handoff)
        let canvas = NSView()
        let scroll = LongImageScrollView.container(for: canvas, source: input, enabled: true) as! LongImageScrollView
        scroll.scrollerStyle = .overlay
        scroll.setFrameSize(CGSize(width: 680, height: 512))
        scroll.layoutSubtreeIfNeeded()
        precondition(scroll.window == nil && scroll.documentVisibleRect.maxY == canvas.bounds.maxY)
        let viewport = EditorViewport(pixels: document.size, in: canvas.bounds.insetBy(dx: 20, dy: 20))
        try preview("LongImageStart", document, viewport, scroll)
        scroll.contentView.scroll(to: .zero)
        precondition(scroll.documentVisibleRect.minY == 0)
        document.markup.style.width = 6
        let start = CGPoint(x: 455, y: 295)
        let end = CGPoint(x: 535, y: 232)
        precondition(scroll.documentVisibleRect.contains(start) && scroll.documentVisibleRect.contains(end))
        let size = document.size
        var gesture = ShapeGesture(at: viewport.pixel(at: start), scale: viewport.scale,
                                   markup: &document.markup, canCreate: true, imageSize: size)!
        gesture.update(to: viewport.pixel(at: end), shift: false, markup: document.markup)
        precondition(gesture.commit(to: &document.markup) && document.canUndo)
        document.undo()
        precondition(document.renderedImage() === input.crop)
        try preview("LongImageUndo", document, viewport, scroll)
        document.redo()
        precondition(document.markup.marks.count == 1)
        try preview("LongImageRedo", document, viewport, scroll)
        try write("LongImageOutput", document.outputPNG())
    }

    private static func bitmap(_ width: Int, _ height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    private static func journal() -> CGImage {
        let context = bitmap(1280, 4032)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        context.setFillColor(ShapeStyle(rgb: 0xF8F6F0).color)
        context.fill(CGRect(x: 0, y: 0, width: 1280, height: 4032))
        func text(_ string: String, x: CGFloat, y: CGFloat, size: CGFloat, color: Int) {
            let font = size > 40 ? NSFont.systemFont(ofSize: size, weight: .semibold)
                : NSFont.monospacedSystemFont(ofSize: size, weight: .medium)
            (string as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
                .font: font, .foregroundColor: NSColor(cgColor: ShapeStyle(rgb: color).color)!
            ])
        }
        for (night, y) in [(false, CGFloat(3048)), (true, CGFloat(184))] {
            context.draw(LakeScene(night: night, scale: 1).draw(), in: CGRect(x: 0, y: y, width: 1280, height: 800))
            let base: CGFloat = night ? 0 : 3848
            text(night ? "END    /    FRAME 24" : "START    /    FRAME 01",
                 x: 56, y: base + 110, size: 26, color: 0x9A4B38)
            text(night ? "Cabin lights" : "Light on the lake", x: 52, y: base + 28, size: 60, color: 0x182D49)
            text(night ? "19:55" : "18:00", x: 1090, y: base + 52, size: 36, color: 0x425977)
        }
        for i in 0..<24 {
            let y = CGFloat(2988 - i * 86)
            text(String(format: "%02d", i + 1), x: 56, y: y, size: 30, color: 0x9A4B38)
            text(String(format: "%02d:%02d", 18 + i / 12, i * 5 % 60), x: 178, y: y, size: 30, color: 0x182D49)
            context.setFillColor(NSColor(srgbRed: 0.96 - CGFloat(i) * 0.035, green: 0.62 - CGFloat(i) * 0.02,
                                         blue: 0.50, alpha: 1).cgColor)
            context.fill(CGRect(x: 375, y: y + 7, width: 850 - CGFloat(i) * 33, height: 24))
        }
        return context.makeImage()!
    }

    private static func preview(_ name: String, _ document: EditorDocument, _ viewport: EditorViewport,
                                _ scroll: NSScrollView) throws {
        let context = bitmap(1360, 1240)
        context.scaleBy(x: 2, y: 2)
        context.setFillColor(ShapeStyle(rgb: 0x191C22).color)
        context.fill(CGRect(x: 0, y: 0, width: 680, height: 620))
        context.saveGState()
        let visible = scroll.documentVisibleRect
        context.clip(to: CGRect(origin: CGPoint(x: 0, y: 108), size: visible.size))
        context.translateBy(x: viewport.frame.minX, y: 108 + viewport.frame.minY - visible.minY)
        context.scaleBy(x: viewport.scale, y: viewport.scale)
        precondition(document.draw(in: context, selectionScale: viewport.scale))
        context.restoreGState()

        let toolbar = ShotToolbar(contents: .editorActions) { _ in }
        toolbar.frame.size = toolbar.preferredSize
        toolbar.update(state: ShotToolbarState(selectedTool: .rectangle, canUndo: document.canUndo,
                                               canRedo: document.canRedo, canOutput: true))
        toolbar.layout()
        paint(toolbar, at: CGPoint(x: 340 - toolbar.frame.width / 2, y: 12), in: context)
        let styles = ShapeStyleControls(compact: false) { _ in }
        styles.frame.size = styles.intrinsicContentSize
        styles.update(document.markup.style)
        paint(styles, at: CGPoint(x: 340 - styles.frame.width / 2, y: 64), in: context)
        try write(name, context.makeImage()?.screenshotPNG())
    }

    private static func paint(_ view: NSView, at origin: CGPoint, in context: CGContext) {
        precondition(view.window == nil)
        view.layoutSubtreeIfNeeded()
        NSGraphicsContext.saveGraphicsState()
        context.saveGState()
        context.translateBy(x: origin.x, y: origin.y)
        if view.isFlipped {
            context.translateBy(x: 0, y: view.bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: view.isFlipped)
        if let layer = view.layer, layer.backgroundColor != nil { layer.render(in: context) }
        if let slider = view as? NSSlider {
            slider.cell?.draw(withFrame: slider.bounds, in: slider)
        } else {
            view.draw(view.bounds)
        }
        context.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
        for item in view.subviews where !item.isHidden {
            let y = view.isFlipped ? view.bounds.height - item.frame.maxY : item.frame.minY
            paint(item, at: CGPoint(x: origin.x + item.frame.minX, y: origin.y + y), in: context)
        }
    }

    private static func write(_ name: String, _ data: Data?) throws {
        guard let data, let png = ScreenshotFile.rasterOnlyPNG(data) else { throw CocoaError(.fileWriteUnknown) }
        let path = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
        try png.write(to: path, options: .atomic)
    }
}
