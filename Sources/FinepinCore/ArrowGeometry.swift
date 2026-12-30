import CoreGraphics

/// Endpoints live in source pixels. A straight line and an arrow share the
/// same shaft, rounded stroke, endpoint edits and exact distance test.
struct LineGeometry: Codable, Equatable {
    enum Endpoint { case start, end }

    let start: CGPoint
    let end: CGPoint

    var valid: Bool {
        start != end && [start.x, start.y, end.x, end.y].allSatisfy(\.isFinite)
    }

    func snappedTo15Degrees() -> Self {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let distance = hypot(dx, dy)
        let step = CGFloat.pi / 12
        // Source y increases downwards. Round the magnitude, then restore
        // the sign. Allow a few ulps for half steps after atan2 and division.
        let units = abs(atan2(dy, dx)) / step
        let index = (units + 32 * CGFloat.ulpOfOne).rounded(.toNearestOrAwayFromZero)
        let angle = index * step
        // Exact axial components avoid clipping an edge-aligned line to zero.
        let x = index == 6 ? 0 : distance * cos(angle)
        let y = index == 0 || index == 12 ? 0 : distance * sin(angle)
        return Self(start: start, end: CGPoint(x: start.x + x, y: start.y + (dy < 0 ? -y : y)))
    }

    // A new stroke starts inside the crop. Stop both coordinates at the
    // first edge the segment reaches, keeping its direction and a visible tip.
    func clipped(to bounds: CGRect) -> Self {
        let x = min(bounds.maxX, max(bounds.minX, end.x))
        let y = min(bounds.maxY, max(bounds.minY, end.y))
        guard x != end.x || y != end.y else { return self }
        let dx = end.x - start.x
        let dy = end.y - start.y
        let tx = x == end.x ? 1 : (x - start.x) / dx
        let ty = y == end.y ? 1 : (y - start.y) / dy
        let tip = CGPoint(x: tx <= ty ? x : start.x + dx * ty,
                          y: ty <= tx ? y : start.y + dy * tx)
        return Self(start: start, end: tip)
    }

    func offset(by delta: CGSize) -> Self {
        Self(start: CGPoint(x: start.x + delta.width, y: start.y + delta.height),
             end: CGPoint(x: end.x + delta.width, y: end.y + delta.height))
    }

    func moving(_ endpoint: Endpoint, by delta: CGSize) -> Self {
        let point = endpoint == .start ? start : end
        let moved = CGPoint(x: point.x + delta.width, y: point.y + delta.height)
        return Self(start: endpoint == .start ? moved : start, end: endpoint == .end ? moved : end)
    }

    private func path(wings: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.move(to: start)
        path.addLine(to: end)
        for wing in wings {
            path.move(to: end)
            path.addLine(to: wing)
        }
        return path
    }

    func stroke(in context: CGContext, wings: [CGPoint] = []) {
        context.saveGState()
        context.setLineCap(.round)
        context.addPath(path(wings: wings))
        context.strokePath()
        context.restoreGState()
    }

    func hidden(in crop: CGRect, width: CGFloat, wings: [CGPoint] = []) -> Bool {
        if crop.contains(start) || crop.contains(end) { return false }
        let outline = path(wings: wings).copy(strokingWithWidth: width, lineCap: .round,
                                              lineJoin: .miter, miterLimit: 10)
        return !outline.intersects(CGPath(rect: crop, transform: nil))
    }

    func hits(_ point: CGPoint, radius: CGFloat) -> Bool {
        let dx = start.x - end.x
        let dy = start.y - end.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return false }
        let t = ((point.x - end.x) * dx + (point.y - end.y) * dy) / lengthSquared
        let clipped = min(1, max(0, t))
        return hypot(point.x - end.x - clipped * dx, point.y - end.y - clipped * dy) <= radius
    }
}

/// Keep the original stored keys so existing arrow histories round-trip.
struct ArrowGeometry: Codable, Equatable {
    let start: CGPoint
    let end: CGPoint
    let headLength: CGFloat
    var line: LineGeometry { LineGeometry(start: start, end: end) }

    init(start: CGPoint, end: CGPoint, width: Int, imageWidth: CGFloat) {
        self.start = start
        self.end = end
        headLength = max(CGFloat(width) * 4, imageWidth * 0.012)
    }

    private init(line: LineGeometry, headLength: CGFloat) {
        start = line.start
        end = line.end
        self.headLength = headLength
    }

    var valid: Bool { line.valid && headLength.isFinite && headLength > 0 }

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
        Self(line: line.offset(by: delta), headLength: headLength)
    }

    func moving(_ endpoint: LineGeometry.Endpoint, by delta: CGSize) -> Self {
        Self(line: line.moving(endpoint, by: delta), headLength: headLength)
    }

    func stroke(in context: CGContext) { line.stroke(in: context, wings: wings) }

    func hits(_ point: CGPoint, radius: CGFloat) -> Bool {
        line.hits(point, radius: radius) || wings.contains { LineGeometry(start: $0, end: end).hits(point, radius: radius) }
    }
}
