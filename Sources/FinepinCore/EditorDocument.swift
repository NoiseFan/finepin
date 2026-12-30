import CoreGraphics
import Foundation

/// Original source geometry and the exact, unscaled bitmap for the new editor.
struct EditorSource {
    let sessionID: UUID
    let imageSize: AnnotationHandoff.PixelSize
    let selection: AnnotationHandoff.PixelRect
    let crop: CGImage
    let markup: ShapeMarkup

    init(sessionID: UUID, image: CGImage, selection: CGRect? = nil,
         markup: ShapeMarkup = ShapeMarkup()) throws {
        self.markup = markup
        self.sessionID = sessionID
        imageSize = try .init(width: image.width, height: image.height)
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let rect = selection ?? full
        guard rect == rect.integral, full.contains(rect), !rect.isEmpty else {
            throw AnnotationHandoff.ValidationError.invalidSelection
        }
        self.selection = try .init(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
        guard let crop = rect == full ? image : image.cropping(to: rect) else {
            throw AnnotationHandoff.ValidationError.invalidSelection
        }
        self.crop = crop
    }

    func handoff(sourceDismissed: Bool, destinationFocused: Bool) throws -> AnnotationHandoff {
        try AnnotationHandoff(sessionID: sessionID, source: .quickActions, destination: .editor,
                              imageSize: imageSize, selection: selection,
                              history: markup.history(),
                              draft: nil, style: .init(tool: markup.tool, colorHex: markup.style.hex, fontSize: 16),
                              focus: .canvas, sourceDismissed: sourceDismissed, destinationFocused: destinationFocused)
    }
}

/// Both surfaces draw in crop pixels. The selection controls and gesture
/// preview are deliberately separate from the committed export path.
struct EditorDocument {
    let image: CGImage
    let handoff: AnnotationHandoff?
    var markup: ShapeMarkup
    var canUndo: Bool { markup.canUndo }
    var canRedo: Bool { markup.canRedo }
    var size: CGSize { CGSize(width: image.width, height: image.height) }

    init(crop: CGImage) {
        image = crop
        handoff = nil
        markup = ShapeMarkup()
    }

    init(source: EditorSource, accepted handoff: AnnotationHandoff) throws {
        guard source.sessionID == handoff.sessionID, source.imageSize == handoff.imageSize,
              source.selection == handoff.selection, [.rectangle, .arrow].contains(handoff.style.tool),
              handoff.focus == .canvas, handoff.draft == nil else {
            throw AnnotationHandoff.ValidationError.invalidHistory
        }
        self.handoff = handoff
        image = source.crop
        markup = try ShapeMarkup(history: handoff.history, tint: handoff.style.colorHex)
        guard markup.tool == handoff.style.tool else { throw AnnotationHandoff.ValidationError.invalidHistory }
    }

    mutating func append(_ rect: CGRect) {
        guard !rect.isEmpty else { return }
        markup.commit(ShapeMark(rect: rect, style: markup.style), replacing: nil)
    }

    mutating func undo() { markup.undo() }
    mutating func redo() { markup.redo() }

    func draw(in context: CGContext, gesture: ShapeGesture? = nil, selectionScale: CGFloat? = nil,
              includeImage: Bool = true) {
        context.saveGState()
        defer { context.restoreGState() }
        let bounds = CGRect(origin: .zero, size: size)
        context.clip(to: bounds)
        if includeImage { context.draw(image, in: bounds) }
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        func drawMark(_ mark: ShapeMark) {
            context.setStrokeColor(mark.style.color)
            context.setLineWidth(CGFloat(mark.style.width))
            switch mark.geometry {
            case .rectangle(let rect): context.stroke(rect)
            case .arrow(let arrow): arrow.stroke(in: context)
            }
        }
        for (index, mark) in markup.marks.enumerated() {
            if gesture?.target.index == index, let preview = gesture?.preview { drawMark(preview) }
            else { drawMark(mark) }
        }
        if gesture?.target == .create, let preview = gesture?.preview { drawMark(preview) }
        if let scale = selectionScale, let index = markup.selected {
            let selected = gesture?.preview ?? markup.marks[index]
            if let rect = selected.rect {
                context.setLineWidth(1 / scale)
                context.setStrokeColor(gray: markup.style.rgb == 0xFFFFFF ? 0 : 1, alpha: 0.9)
                context.stroke(rect)
                context.setLineWidth(1.5 / scale)
                context.setStrokeColor(markup.style.color)
                context.setLineDash(phase: 0, lengths: [4 / scale, 3 / scale])
                context.stroke(rect)
                context.setLineDash(phase: 0, lengths: [])
            }
            context.setLineWidth(1.5 / scale)
            context.setStrokeColor(markup.style.color)
            context.setFillColor(gray: 1, alpha: 1)
            for (center, _) in selected.handles {
                let circle = CGRect(x: center.x - 4 / scale, y: center.y - 4 / scale,
                                    width: 8 / scale, height: 8 / scale)
                context.fillEllipse(in: circle)
                context.strokeEllipse(in: circle)
            }
        }
    }

    func renderedImage() -> CGImage? {
        guard !markup.marks.isEmpty else { return image }
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(in: context)
        return context.makeImage()
    }
}

struct EditorViewport {
    let frame: CGRect
    let scale: CGFloat

    init(pixels: CGSize, in bounds: CGRect) {
        scale = min(bounds.width / pixels.width, bounds.height / pixels.height)
        let width = pixels.width * scale
        let height = pixels.height * scale
        frame = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    func pixel(at point: CGPoint) -> CGPoint {
        let x = min(max(frame.minX, point.x), frame.maxX)
        let y = min(max(frame.minY, point.y), frame.maxY)
        return CGPoint(x: (x - frame.minX) / scale, y: (frame.maxY - y) / scale)
    }
}
