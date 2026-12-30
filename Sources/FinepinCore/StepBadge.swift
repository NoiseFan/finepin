import AppKit
import CoreText

/// Shared by the canvas, style preview and export. Keep the type in points,
/// then scale the entire badge so capture scale cannot change its proportions.
enum StepBadge {
    static let diameter: CGFloat = 23

    private static func line(_ number: Int, rgb: Int) -> CTLine {
        let font = NSFont(name: "Inter-Medium", size: 12) ?? .systemFont(ofSize: 12, weight: .medium)
        let color = CGColor(gray: rgb == 0xFFFFFF ? 0 : 1, alpha: 1)
        return CTLineCreateWithAttributedString(NSAttributedString(string: String(number), attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]))
    }

    static func width(for number: Int) -> CGFloat {
        guard number > 99 else { return diameter }
        // The two-digit specimen has a 16 pt text frame and 3.5 pt on each side.
        return max(diameter + 1, ceil(CTLineGetTypographicBounds(line(number, rgb: 0), nil, nil, nil)) + 7)
    }

    static func path(in bounds: CGRect) -> CGPath {
        let r = bounds.height / 2
        return CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    static func draw(_ number: Int, style: ShapeStyle, at center: CGPoint, scale: CGFloat, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: center.x, y: center.y)
        context.scaleBy(x: scale, y: -scale)
        let bounds = CGRect.zero.insetBy(dx: -width(for: number) / 2, dy: -diameter / 2)
        context.addPath(path(in: bounds))
        context.setFillColor(style.color)
        context.fillPath()
        let label = line(number, rgb: style.rgb)
        let ink = CTLineGetBoundsWithOptions(label, .useGlyphPathBounds)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: -ink.midX, y: -ink.midY)
        CTLineDraw(label, context)
    }
}

extension StepAnnotation {
    var bounds: CGRect {
        CGRect(origin: center, size: .zero)
            .insetBy(dx: -StepBadge.width(for: number) * scale / 2, dy: -StepBadge.diameter * scale / 2)
    }

    /// Distance to the segment between the two semicircle centers. A crop
    /// touching just the bounding box corner must not leave a selectable step.
    private func distance(to rect: CGRect) -> CGFloat {
        let frame = bounds
        let r = frame.height / 2
        let dx = max(0, frame.minX + r - rect.maxX, rect.minX - frame.maxX + r)
        let dy = max(0, center.y - rect.maxY, rect.minY - center.y)
        return hypot(dx, dy)
    }

    func hits(_ point: CGPoint) -> Bool {
        distance(to: CGRect(origin: point, size: .zero)) <= StepBadge.diameter * scale / 2
    }

    func visible(in crop: CGRect) -> Bool {
        !crop.isEmpty && distance(to: crop) < StepBadge.diameter * scale / 2
    }
}
