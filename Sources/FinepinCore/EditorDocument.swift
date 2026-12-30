import CoreGraphics
import Foundation

/// Original source geometry and the exact, unscaled bitmap for the new editor.
struct EditorSource {
    let sessionID: UUID
    let imageSize: AnnotationHandoff.PixelSize
    let selection: AnnotationHandoff.PixelRect
    let crop: CGImage

    init(sessionID: UUID, image: CGImage, selection: CGRect? = nil) throws {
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
        // Quick Actions has no committed annotations or draft yet.
        try AnnotationHandoff(sessionID: sessionID, source: .quickActions, destination: .editor,
                              imageSize: imageSize, selection: selection,
                              history: .init(revision: 0, undoCount: 0, redoCount: 0, encodedAnnotations: Data()),
                              draft: nil, style: .init(tool: .rectangle, colorHex: "#FF3B30", fontSize: 16),
                              focus: .canvas, sourceDismissed: sourceDismissed, destinationFocused: destinationFocused)
    }
}

/// Rectangles use top-left pixel coordinates relative to the crop. The cursor
/// separates committed operations from the redo branch.
struct EditorDocument {
    let image: CGImage
    let handoff: AnnotationHandoff
    private var rectangles: [CGRect]
    private var cursor: Int
    var canUndo: Bool { cursor > 0 }
    var canRedo: Bool { cursor < rectangles.count }
    var size: CGSize { CGSize(width: image.width, height: image.height) }

    init(source: EditorSource, accepted handoff: AnnotationHandoff) throws {
        guard source.sessionID == handoff.sessionID, source.imageSize == handoff.imageSize,
              source.selection == handoff.selection, handoff.style.tool == .rectangle,
              handoff.focus == .canvas, handoff.draft == nil else {
            throw AnnotationHandoff.ValidationError.invalidHistory
        }
        self.handoff = handoff
        image = source.crop
        let history = handoff.history
        rectangles = history.encodedAnnotations.isEmpty ? [] :
            try JSONDecoder().decode([CGRect].self, from: history.encodedAnnotations)
        cursor = history.undoCount
        let bounds = CGRect(origin: .zero, size: size)
        guard cursor <= rectangles.count, history.redoCount == rectangles.count - cursor,
              rectangles.allSatisfy({ !$0.isEmpty && bounds.contains($0) }) else {
            throw AnnotationHandoff.ValidationError.invalidHistory
        }
    }

    mutating func append(_ rect: CGRect) {
        let clipped = rect.standardized.intersection(CGRect(origin: .zero, size: size))
        guard !clipped.isEmpty else { return }
        rectangles.removeSubrange(cursor...)
        rectangles.append(clipped)
        cursor += 1
    }

    mutating func undo() { if canUndo { cursor -= 1 } }
    mutating func redo() { if canRedo { cursor += 1 } }

    func draw(in context: CGContext, preview: CGRect? = nil) {
        context.saveGState()
        defer { context.restoreGState() }
        let bounds = CGRect(origin: .zero, size: size)
        context.clip(to: bounds)
        context.draw(image, in: bounds)
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        let rgb = Int(handoff.style.colorHex.dropFirst(), radix: 16)!
        context.setStrokeColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                               blue: CGFloat(rgb & 255) / 255, alpha: 1)
        context.setLineWidth(3)
        for rect in rectangles.prefix(cursor) { context.stroke(rect) }
        if let preview { context.stroke(preview) }
    }

    func renderedImage() -> CGImage? {
        guard canUndo else { return image }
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
