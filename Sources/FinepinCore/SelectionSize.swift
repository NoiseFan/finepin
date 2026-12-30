import CoreGraphics

/// Editable values are exact crop pixels. A scroll session freezes the
/// original AppKit size separately, without replacing the crop or its ratio.
struct SelectionSize {
    enum Axis { case width, height }

    private(set) var lockedSize: CGSize?
    private(set) var frozenPoints: CGSize?

    mutating func toggleLock(for pixels: CGSize) {
        guard frozenPoints == nil, pixels.width > 0, pixels.height > 0 else { return }
        lockedSize = lockedSize == nil ? pixels : nil
    }

    mutating func setFrozenPoints(_ points: CGSize?) {
        if frozenPoints == nil || points == nil { frozenPoints = points }
    }

    static func value(_ text: String) -> Int? {
        guard text.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(text), value > 0 else { return nil }
        return value
    }

    struct Adjustment {
        let selection: CGRect
        let pixels: CGRect
        let start: CGPoint
        let handle: RectangleHandle?
    }

    var handles: [RectangleHandle] { frozenPoints == nil ? RectangleHandle.allCases : [] }

    func handle(at point: CGPoint, in selection: CGRect) -> RectangleHandle? {
        func distance(_ handle: RectangleHandle) -> CGFloat {
            let center = handle.point(in: selection)
            return hypot(center.x - point.x, center.y - point.y)
        }
        return handles.filter { distance($0) <= 6 }.min { distance($0) < distance($1) }
    }

    // A finalized region can be adjusted before the first annotation exists.
    // An active drawing tool still owns the interior. The window picker gets
    // all other starts, including a new drag outside the existing selection.
    func adjustment(at point: CGPoint, selection: CGRect, pixels: CGRect?, toolActive: Bool) -> Adjustment? {
        guard frozenPoints == nil, let pixels else { return nil }
        let handle = handle(at: point, in: selection)
        guard handle != nil || (!toolActive && selection.contains(point)) else { return nil }
        return Adjustment(selection: selection, pixels: pixels, start: point, handle: handle)
    }

    func adjusted(_ adjustment: Adjustment, to point: CGPoint, in bounds: CGRect, image: CGSize) -> CGRect? {
        guard frozenPoints == nil, !bounds.isEmpty else { return nil }
        if point == adjustment.start { return adjustment.selection }
        let dx = point.x - adjustment.start.x
        let dy = point.y - adjustment.start.y
        let delta = CGSize(width: dx * image.width / bounds.width, height: dy * image.height / bounds.height)
        let pixels = adjustment.pixels
        if let handle = adjustment.handle {
            let unit = handle.point(in: CGRect(x: 0, y: 0, width: 1, height: 1))
            if let resized = dragging(pixels, handle: unit, delta: delta, image: image) {
                return Self.points(for: resized, in: bounds, image: image)
            }
            let next = handle.resized(adjustment.selection, delta: CGSize(width: dx, height: dy),
                                      constrained: false, allowFlip: false)
            return next.intersection(bounds)
        }
        // Translate by integral source pixels so fractional display scales
        // cannot change either dimension while moving a locked selection.
        let x = min(image.width - pixels.maxX, max(-pixels.minX, delta.width.rounded()))
        let y = min(image.height - pixels.maxY, max(-pixels.minY, -delta.height.rounded()))
        return Self.points(for: pixels.offsetBy(dx: x, dy: y), in: bounds, image: image)
    }

    /// The image origin is at the top left. Keep the lower left stationary
    /// until moving the crop is necessary to fit the requested dimensions.
    func resizing(_ pixels: CGRect, axis: Axis, value: Int, image: CGSize) -> CGRect? {
        guard frozenPoints == nil, value > 0, !pixels.isEmpty,
              CGRect(origin: .zero, size: image).contains(pixels) else { return nil }
        let requested = CGFloat(value)
        var size = pixels.size
        if let lockedSize {
            let factor = min(requested / (axis == .width ? lockedSize.width : lockedSize.height),
                             image.width / lockedSize.width, image.height / lockedSize.height)
            size.width = max(1, (lockedSize.width * factor).rounded())
            size.height = max(1, (lockedSize.height * factor).rounded())
        } else if axis == .width {
            size.width = min(requested, image.width)
        } else {
            size.height = min(requested, image.height)
        }
        return CGRect(x: min(pixels.minX, image.width - size.width), y: max(0, pixels.maxY - size.height),
                      width: size.width, height: size.height)
    }

    /// For a locked handle drag, resize about the opposite corner or edge
    /// midpoint. Constrain both axes together before rounding to whole pixels.
    func dragging(_ pixels: CGRect, handle: CGPoint, delta: CGSize, image: CGSize) -> CGRect? {
        guard frozenPoints == nil, let lockedSize else { return nil }
        if delta == .zero { return pixels }
        let anchor = CGPoint(x: pixels.minX + pixels.width * (1 - handle.x),
                             y: pixels.minY + pixels.height * handle.y)
        let dx = (handle.x * 2 - 1) * delta.width
        let dy = (handle.y * 2 - 1) * delta.height
        let useWidth = handle.y == 0.5 || (handle.x != 0.5 && abs(dx / pixels.width) >= abs(dy / pixels.height))
        let requested = useWidth ? (pixels.width + dx) / lockedSize.width : (pixels.height + dy) / lockedSize.height
        func room(at point: CGFloat, toward end: CGFloat, length: CGFloat) -> CGFloat {
            if end == 0.5 { return 2 * min(point, length - point) }
            return end == 0 ? point : length - point
        }
        let factor = min(requested, room(at: anchor.x, toward: handle.x, length: image.width) / lockedSize.width,
                         room(at: anchor.y, toward: 1 - handle.y, length: image.height) / lockedSize.height)
        let width = max(1, (lockedSize.width * factor).rounded())
        let height = max(1, (lockedSize.height * factor).rounded())
        return CGRect(x: (anchor.x - width * (1 - handle.x)).rounded(), y: (anchor.y - height * handle.y).rounded(),
                      width: width, height: height)
    }

    static func points(for pixels: CGRect, in bounds: CGRect, image: CGSize) -> CGRect {
        let x = bounds.width / image.width
        let y = bounds.height / image.height
        return CGRect(x: bounds.minX + pixels.minX * x, y: bounds.maxY - pixels.maxY * y,
                      width: pixels.width * x, height: pixels.height * y)
    }

    static func pixels(for rect: CGRect, in bounds: CGRect, image: CGSize) -> CGRect? {
        let x = image.width / max(1, bounds.width)
        let y = image.height / max(1, bounds.height)
        // A round trip through a fractional display scale must not add a
        // spurious pixel when the unrounded edge is e.g. 35.00000000000001.
        func snap(_ value: CGFloat) -> CGFloat {
            abs(value.rounded() - value) < 1e-7 ? value.rounded() : value
        }
        let left = max(0, floor(snap((rect.minX - bounds.minX) * x)))
        let top = max(0, floor(snap((bounds.maxY - rect.maxY) * y)))
        let right = min(image.width, ceil(snap((rect.maxX - bounds.minX) * x)))
        let bottom = min(image.height, ceil(snap((bounds.maxY - rect.minY) * y)))
        guard right > left, bottom > top else { return nil }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    static func frame(size: CGSize, beside rect: CGRect, in visible: CGRect, avoiding obstacles: [CGRect]) -> CGRect {
        let gap: CGFloat = 8
        let x = max(visible.minX, min(rect.minX, visible.maxX - size.width))
        let preferred = rect.maxY + gap
        let candidates = [preferred, rect.maxY - gap - size.height, rect.minY - gap - size.height]
            + obstacles.flatMap { [$0.minY - gap - size.height, $0.maxY + gap] }
        let frames = candidates.map {
            CGRect(x: x, y: min(max($0, visible.minY), visible.maxY - size.height), width: size.width, height: size.height)
        }
        return frames.first { frame in !obstacles.contains { $0.intersects(frame) } } ?? frames[0]
    }
}
