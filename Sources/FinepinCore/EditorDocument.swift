import CoreGraphics
import Foundation

/// Original source geometry and the exact, unscaled bitmap for the new editor.
struct EditorSource {
    let sessionID: UUID
    let surface: AnnotationHandoff.Surface
    let imageSize: AnnotationHandoff.PixelSize
    let selection: AnnotationHandoff.PixelRect
    let crop: CGImage
    let mosaic: MosaicSource
    let markup: ShapeMarkup
    let scale: CGFloat
    let draft: PendingText?

    init(sessionID: UUID, image: CGImage, selection: CGRect? = nil,
         markup: ShapeMarkup = ShapeMarkup(), scale: CGFloat = 1, draft: PendingText? = nil,
         mosaic: MosaicSource? = nil, surface: AnnotationHandoff.Surface = .quickActions) throws {
        guard surface == .quickActions || (surface == .pin && draft == nil) else {
            throw AnnotationHandoff.ValidationError.invalidHistory
        }
        self.surface = surface
        guard mosaic == nil || mosaic?.image === image else { throw AnnotationHandoff.ValidationError.invalidImageSize }
        self.mosaic = mosaic ?? MosaicSource(image: image)
        guard scale.isFinite, scale > 0 else { throw AnnotationHandoff.ValidationError.invalidImageSize }
        self.scale = scale
        self.draft = draft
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
        try AnnotationHandoff(sessionID: sessionID, source: surface, destination: .editor,
                              imageSize: imageSize, selection: selection,
                              history: markup.history(),
                              draft: draft?.payload(),
                              style: .init(tool: markup.tool, colorHex: markup.style.hex,
                                           fontSize: markup.tool == .text ? Double(markup.style.width) : 16),
                              focus: draft == nil ? .canvas : .annotationInput, sourceDismissed: sourceDismissed, destinationFocused: destinationFocused)
    }
}

/// Both surfaces draw in crop pixels. The selection controls and gesture
/// preview are deliberately separate from the committed export path.
struct EditorDocument {
    private(set) var image: CGImage
    let mosaic: MosaicSource
    private(set) var offset: CGPoint
    let handoff: AnnotationHandoff?
    let scale: CGFloat
    // Revalidate every selection write, including changes made by history
    // replay, staged input and direct markup assignment during handoff.
    var markup: ShapeMarkup {
        didSet { markup.clearHiddenSelection(in: size) }
    }
    var canUndo: Bool { markup.canUndo }
    var canRedo: Bool { markup.canRedo }
    var size: CGSize { CGSize(width: image.width, height: image.height) }

    init(crop: CGImage, scale: CGFloat = 1, mosaic: MosaicSource? = nil, offset: CGPoint = .zero) {
        self.mosaic = mosaic ?? MosaicSource(image: crop)
        self.offset = offset
        self.scale = scale
        image = crop
        handoff = nil
        markup = ShapeMarkup()
    }

    mutating func recrop(to rect: CGRect) -> Bool {
        let full = CGRect(x: 0, y: 0, width: mosaic.image.width, height: mosaic.image.height)
        guard full.contains(rect), rect == rect.integral, !rect.isEmpty,
              let next = mosaic.image.cropping(to: rect) else { return false }
        image = next
        markup.translateOrigin(by: CGSize(width: offset.x - rect.minX, height: offset.y - rect.minY))
        offset = rect.origin
        return true
    }

    init(source: EditorSource, accepted handoff: AnnotationHandoff) throws {
        guard source.surface == handoff.source, handoff.destination == .editor,
              source.sessionID == handoff.sessionID, source.imageSize == handoff.imageSize,
              source.selection == handoff.selection,
              [.rectangle, .ellipse, .line, .arrow, .pen, .highlighter, .text, .mosaic, .regionHighlight, .stepNumber].contains(handoff.style.tool),
              handoff.draft == (try source.draft?.payload()) else {
            throw AnnotationHandoff.ValidationError.invalidHistory
        }
        self.handoff = handoff
        scale = source.scale
        image = source.crop
        mosaic = source.mosaic
        offset = CGPoint(x: source.selection.x, y: source.selection.y)
        markup = try ShapeMarkup(history: handoff.history, tint: handoff.style.colorHex)
        markup.clearHiddenSelection(in: size)
        if let draft = handoff.draft, draft.style.tool == .stepNumber {
            guard markup.tool == .stepNumber, let selected = markup.selectedStep,
                  selected.step?.id == draft.annotationID, selected.style.hex == draft.style.colorHex else {
                throw AnnotationHandoff.ValidationError.invalidDraftSelection
            }
        }
        guard markup.tool == handoff.style.tool,
              markup.tool != .text || Double(markup.style.width) == handoff.style.fontSize else {
            throw AnnotationHandoff.ValidationError.invalidHistory
        }
    }

    mutating func append(_ rect: CGRect) {
        guard !rect.isEmpty else { return }
        markup.commit(ShapeMark(rect: rect, style: markup.style), replacing: nil)
    }

    mutating func undo() { markup.undo() }
    mutating func redo() { markup.redo() }

    @discardableResult
    func draw(in context: CGContext, gesture: ShapeGesture? = nil, selectionScale: CGFloat? = nil,
              includeImage: Bool = true, editingID: UUID? = nil, stylePreview: ShapeStyle? = nil) -> Bool {
        var success = true
        context.saveGState()
        defer { context.restoreGState() }
        let bounds = CGRect(origin: .zero, size: size)
        context.clip(to: bounds)
        var stack = markup.marks
        if let preview = gesture?.preview {
            if let index = gesture?.target.index { stack[index] = preview }
            else { stack.append(preview) }
        } else if let index = markup.selected, let stylePreview {
            if let text = stack[index].text { stack[index] = ShapeMark(text: text, style: stylePreview) }
            if let rect = stack[index].highlight { stack[index] = ShapeMark(highlight: rect, style: stylePreview) }
        }
        let highlights = stack.compactMap { mark -> CGRect? in
            guard let rect = mark.highlight, !rect.intersection(bounds).isEmpty else { return nil }
            return rect
        }
        // Only a new stroke can be painted over the complete committed stack.
        // Exports, in-place edits, and drafts must replay the actual layers.
        let usePreview = gesture?.target == .create && editingID == nil && stylePreview == nil
            && highlights.isEmpty && markup.hasMosaic
        let committed = usePreview ? mosaic.committedPreview(for: self) : nil
        if let committed {
            context.draw(committed, in: bounds)
        } else if includeImage {
            context.draw(image, in: bounds)
        }
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        func shade(_ area: CGRect) {
            guard !highlights.isEmpty, area.intersects(bounds) else { return }
            context.saveGState()
            defer { context.restoreGState() }
            context.setShouldAntialias(false)
            context.clip(to: area)
            context.exclude(highlights, from: bounds)
            context.setFillColor(gray: 0, alpha: 0.6)
            context.fill(bounds)
        }
        func drawMark(_ mark: ShapeMark) {
            context.setStrokeColor(mark.style.color)
            context.setLineWidth(CGFloat(mark.style.width))
            switch mark.geometry {
            case .mosaic(let rect):
                if !mosaic.draw(rect: rect, block: mark.style.width, offset: offset, in: context) { success = false }
                // Mosaic replaces the entire rect from the original grid,
                // including alpha. Shade only those freshly replaced pixels.
                shade(rect)
            case .step(let step):
                StepBadge.draw(step.number, style: mark.style, at: step.center, scale: step.scale, in: context)
            case .text(let text):
                if editingID != text.id { text.layout(style: mark.style).draw(at: text.origin, in: context) }
            case .rectangle(let rect): context.stroke(rect)
            case .ellipse(let rect): context.strokeEllipse(in: rect)
            case .regionHighlight(let rect):
                if mark.style.width > 0 && !rect.intersection(bounds).isEmpty { context.stroke(rect) }
            case .freehand(let stroke): stroke.stroke(in: context)
            case .line(let line): line.stroke(in: context)
            case .arrow(let arrow): arrow.stroke(in: context)
            }
        }
        if committed != nil {
            if let preview = gesture?.preview { drawMark(preview) }
        } else {
            // Keep all strokes in chronological order. Moving drawings above
            // a later mosaic would reveal redacted text and shapes.
            shade(bounds)
            for mark in stack { drawMark(mark) }
        }
        if let scale = selectionScale, scale.isFinite, scale > 0, let index = markup.selected {
            let selected = gesture?.preview ?? markup.marks[index]
            if selected.hiddenByCrop(size) { return success }
            context.exclude(markup.mosaicsAboveSelection, from: bounds)
            if let text = selected.text {
                if editingID != nil { return success }
                let style = stylePreview ?? selected.style
                context.setLineWidth(1 / scale)
                context.setLineDash(phase: 0, lengths: [4 / scale, 3 / scale])
                context.setStrokeColor(style.color)
                context.stroke(text.bounds(style: style))
                return success
            }
            drawControls(for: selected, scale: scale, in: context)
        }
        return success
    }

    private func drawControls(for selected: ShapeMark, scale: CGFloat, in context: CGContext) {
        let unit = 1 / scale
        if let step = selected.step {
            context.addPath(StepBadge.path(in: step.bounds.insetBy(dx: -2 * unit, dy: -2 * unit)))
            context.setStrokeColor(selected.style.color)
            context.setLineWidth(1.5 * unit)
            context.strokePath()
            return
        }
        context.setStrokeColor((markup.selectedHighlight?.style ?? markup.style).color)
        if let rect = selected.rect {
            context.setLineWidth(unit)
            context.setLineDash(phase: 0, lengths: [3 * unit, 2 * unit])
            context.addPath(ShapeMark.guide(in: rect, unit: unit))
            context.strokePath()
        }

        // Core Graphics centers the stroke. Inset by half its width to keep
        // the 2 pt ring inside the 12 pt circle, regardless of the mark width.
        context.setLineDash(phase: 0, lengths: [])
        context.setLineWidth(2 * unit)
        context.setFillColor(gray: 1, alpha: 1)
        let radius = (ShapeMark.handleRadius - 1) * unit
        for (center, _) in selected.handles {
            let circle = CGRect(origin: center, size: .zero).insetBy(dx: -radius, dy: -radius)
            context.fillEllipse(in: circle)
            context.strokeEllipse(in: circle)
        }

        // The guide sits above the handles and extends 1 pt into each white core.
        guard let line = selected.shaft else { return }
        let inset = 3 * unit
        let dx = line.end.x - line.start.x
        let dy = line.end.y - line.start.y
        let length = hypot(dx, dy)
        let span = length - 2 * inset
        guard span > 0, span.isFinite else { return }
        let x = dx / length * inset
        let y = dy / length * inset

        // Fit whole periods near 5 pt, retaining the 3:2 ratio and half a
        // dash at both ends. This keeps the pattern symmetric after a flip.
        let periods = max(1, (span / (5 * unit)).rounded())
        let period = span / periods
        let dash = period * 0.6
        context.setLineWidth(unit)
        context.setLineDash(phase: dash / 2, lengths: [dash, period - dash])
        context.strokeLineSegments(between: [
            CGPoint(x: line.start.x + x, y: line.start.y + y),
            CGPoint(x: line.end.x - x, y: line.end.y - y)
        ])
    }

    func renderedImage() -> CGImage? {
        guard !markup.marks.isEmpty else { return image }
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        guard draw(in: context) else { return nil }
        return context.makeImage()
    }
}

extension CGContext {
    /// Intersect complements one at a time. A single even-odd path with
    /// multiple holes would put their intersections back into the clip.
    func exclude(_ rectangles: [CGRect], from bounds: CGRect) {
        for rect in rectangles where rect.intersects(bounds) {
            addRect(bounds)
            addRect(rect)
            clip(using: .evenOdd)
        }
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

    func pixel(at point: CGPoint, clamped: Bool = true) -> CGPoint {
        let x = clamped ? min(max(frame.minX, point.x), frame.maxX) : point.x
        let y = clamped ? min(max(frame.minY, point.y), frame.maxY) : point.y
        return CGPoint(x: (x - frame.minX) / scale, y: (frame.maxY - y) / scale)
    }
}
