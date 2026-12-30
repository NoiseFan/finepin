import CoreGraphics

/// Bounding box of the stroke centerline, in source pixels.
struct EllipseGeometry {
    let bounds: CGRect

    func hits(_ point: CGPoint, radius: CGFloat) -> Bool {
        let x = abs(point.x - bounds.midX)
        let y = abs(point.y - bounds.midY)
        guard x <= bounds.width / 2 + radius, y <= bounds.height / 2 + radius else { return false }
        // Include the exact boundary even after projecting an oblique point.
        return distance(x, y) <= radius + 16 * max(bounds.width, bounds.height).ulp
    }

    func hidden(in crop: CGRect, width: CGFloat) -> Bool {
        let radius = width / 2
        guard bounds.insetBy(dx: -radius, dy: -radius).intersects(crop) else { return true }
        if crop.contains(bounds) { return false }

        // A centered, axis-aligned ellipse is symmetric and convex. The crop's
        // nearest and farthest offsets bracket all its points in one quadrant.
        let x = bounds.midX
        let y = bounds.midY
        let nearX = max(0, crop.minX - x, x - crop.maxX)
        let nearY = max(0, crop.minY - y, y - crop.maxY)
        if hypot(nearX / (bounds.width / 2), nearY / (bounds.height / 2)) > 1 {
            return distance(nearX, nearY) >= radius
        }
        let farX = max(x - crop.minX, crop.maxX - x)
        let farY = max(y - crop.minY, crop.maxY - y)
        if hypot(farX / (bounds.width / 2), farY / (bounds.height / 2)) < 1 {
            return distance(farX, farY) >= radius
        }
        return false
    }

    /// A radial projection would overestimate the distance near the sloping
    /// sides of a long, thin ellipse. Minimize the Euclidean distance instead.
    private func distance(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
        let a = bounds.width / 2
        let b = bounds.height / 2
        if a == b { return abs(hypot(x, y) - a) }
        // Half the derivative of squared distance to (a cos t, b sin t),
        // divided by sin t cos t, increases monotonically in this quadrant.
        // Bisection also finds the endpoint minimum on either axis.
        var low: CGFloat = 0
        var high = CGFloat.pi / 2
        for _ in 0..<44 {
            let t = (low + high) / 2
            if b * b - a * a + a * x / cos(t) - b * y / sin(t) < 0 {
                low = t
            } else {
                high = t
            }
        }
        let t = (low + high) / 2
        return hypot(a * cos(t) - x, b * sin(t) - y)
    }
}
