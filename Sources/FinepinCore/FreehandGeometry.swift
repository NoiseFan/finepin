import CoreGraphics

/// Samples use original image pixels, just like line endpoints. A stroke is
/// one mark even when it doubles back or crosses an earlier segment.
struct FreehandGeometry: Codable, Equatable {
    enum Kind: String, Codable {
        case pen, highlighter

        var minimumWidth: Int { self == .highlighter ? 5 : 1 }
    }

    let kind: Kind
    private(set) var points: [CGPoint]
    private var centerBounds: CGRect

    init(_ kind: Kind, at start: CGPoint) {
        self.init(kind, points: [start])
    }

    private init(_ kind: Kind, points: [CGPoint]) {
        self.kind = kind
        self.points = points
        centerBounds = points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    mutating func append(_ point: CGPoint) {
        guard point != points.last, point.x.isFinite, point.y.isFinite else { return }
        points.append(point)
        centerBounds = centerBounds.union(CGRect(origin: point, size: .zero))
    }

    // Bounds are derived. Never trust a serialized shortcut for hit testing.
    private enum CodingKeys: CodingKey { case kind, points }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        let samples = try container.decode([CGPoint].self, forKey: .points)
        self.init(kind, points: samples)
        guard valid else { throw AnnotationHandoff.ValidationError.invalidHistory }
    }

    var valid: Bool {
        points.count >= 2 && centerBounds.width.isFinite && centerBounds.height.isFinite
            && points.allSatisfy { $0.x.isFinite && $0.y.isFinite }
            && !zip(points, points.dropFirst()).contains { $0 == $1 }
    }

    func offset(by delta: CGSize) -> Self {
        // Recompute bounds from the translated samples, as history decoding
        // does. Offsetting the old CGRect can round fractional widths differently.
        Self(kind, points: points.map { CGPoint(x: $0.x + delta.width, y: $0.y + delta.height) })
    }

    func bounds(width: CGFloat) -> CGRect {
        centerBounds.insetBy(dx: -width / 2, dy: -width / 2)
    }

    func hits(_ point: CGPoint, radius: CGFloat) -> Bool {
        let box = bounds(width: radius * 2)
        // CGRect.contains excludes the maximum edges. Both edges count here.
        guard point.x >= box.minX, point.x <= box.maxX, point.y >= box.minY, point.y <= box.maxY else { return false }
        return zip(points, points.dropFirst()).contains {
            LineGeometry(start: $0, end: $1).hits(point, radius: radius)
        }
    }

    func hidden(in crop: CGRect, width: CGFloat) -> Bool {
        guard !bounds(width: width).intersection(crop).isEmpty else { return true }
        if let first = points.first, crop.contains(first) { return false }
        // A crop inside the blank middle of a U has no visible stroke.
        let path = CGMutablePath()
        path.addLines(between: points)
        let outline = path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1)
        return !outline.intersects(CGPath(rect: crop, transform: nil))
    }

    func stroke(in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if kind == .highlighter { context.setAlpha(0.5) }
        // A single paint operation applies opacity once even at intersections.
        context.beginPath()
        context.addLines(between: points)
        context.strokePath()
    }
}
