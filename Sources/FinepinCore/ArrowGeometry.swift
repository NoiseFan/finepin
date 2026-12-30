import CoreGraphics

/// The line and both wings share the same shape for hit testing and drawing.
/// The arrow always points to the second endpoint, even after a flip.
struct ArrowGeometry: Codable, Equatable {
    enum Endpoint { case start, end }

    let start: CGPoint
    let end: CGPoint
    let headLength: CGFloat

    init(start: CGPoint, end: CGPoint, width: Int, imageWidth: CGFloat) {
        self.start = start
        self.end = end
        headLength = max(CGFloat(width) * 4, imageWidth * 0.012)
    }

    private init(start: CGPoint, end: CGPoint, headLength: CGFloat) {
        self.start = start
        self.end = end
        self.headLength = headLength
    }

    var valid: Bool {
        start != end && headLength > 0 && [start.x, start.y, end.x, end.y, headLength].allSatisfy(\.isFinite)
    }

    var wings: [CGPoint] {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let angle = atan2(dy, dx)
        let length = min(headLength, hypot(dx, dy))
        return [CGFloat.pi * 0.82, -CGFloat.pi * 0.82].map { offset in
            CGPoint(x: end.x + length * cos(angle + offset), y: end.y + length * sin(angle + offset))
        }
    }

    func offset(by delta: CGSize) -> Self {
        Self(start: CGPoint(x: start.x + delta.width, y: start.y + delta.height),
             end: CGPoint(x: end.x + delta.width, y: end.y + delta.height), headLength: headLength)
    }

    func moving(_ endpoint: Endpoint, by delta: CGSize) -> Self {
        let point = endpoint == .start ? start : end
        let moved = CGPoint(x: point.x + delta.width, y: point.y + delta.height)
        return Self(start: endpoint == .start ? moved : start, end: endpoint == .end ? moved : end,
                    headLength: headLength)
    }

    var path: CGPath {
        let path = CGMutablePath()
        path.move(to: start)
        path.addLine(to: end)
        for wing in wings {
            path.move(to: end)
            path.addLine(to: wing)
        }
        return path
    }

    func stroke(in context: CGContext) {
        context.saveGState()
        context.setLineCap(.round)
        context.addPath(path)
        context.strokePath()
        context.restoreGState()
    }

    func hits(_ point: CGPoint, radius: CGFloat) -> Bool {
        func close(to other: CGPoint) -> Bool {
            let dx = other.x - end.x
            let dy = other.y - end.y
            let lengthSquared = dx * dx + dy * dy
            guard lengthSquared > 0 else { return false }
            let t = ((point.x - end.x) * dx + (point.y - end.y) * dy) / lengthSquared
            let clipped = min(1, max(0, t))
            return hypot(point.x - end.x - clipped * dx, point.y - end.y - clipped * dy) <= radius
        }
        return close(to: start) || wings.contains(where: close)
    }
}
