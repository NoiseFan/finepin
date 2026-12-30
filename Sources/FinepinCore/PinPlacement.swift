import CoreGraphics

/// All geometry here is in AppKit screen points. Source pixels never change
/// with display scale, movement, or preview magnification.
struct PinPlacement: Equatable {
    let original: CGSize
    private(set) var frame: CGRect
    private(set) var step = 10
    var percent: Int { step * 10 }
    var showsControls: Bool { frame.width >= 70 && frame.height >= 70 }

    init(selection: CGRect, visible: CGRect) {
        original = selection.size
        frame = selection
        fit(in: visible)
    }

    func limits(in visible: CGRect) -> ClosedRange<Int> {
        let maximum = max(1, Int(floor(10 * min(visible.width / original.width, visible.height / original.height))))
        let minimum = max(1, Int(ceil(120 / min(original.width, original.height))))
        return min(maximum, minimum)...maximum
    }

    // AppKit aligns a borderless panel to its display's backing pixels.
    // Persist the displayed frame so re-opening cannot accumulate rounding.
    mutating func recordDisplayedFrame(_ actual: CGRect) { frame = actual }

    mutating func fit(in visible: CGRect) {
        zoom(to: step, anchor: CGPoint(x: frame.minX, y: frame.maxY), in: visible)
    }

    mutating func zoom(to target: Int, anchor: CGPoint, in visible: CGRect, continuous: Bool = false) {
        let range = limits(in: visible)
        var next = min(range.upperBound, max(range.lowerBound, target))
        if continuous && ((step < 10 && next > 10) || (step > 10 && next < 10)) { next = 10 }
        let fractionX = (anchor.x - frame.minX) / frame.width
        let fractionY = (anchor.y - frame.minY) / frame.height
        step = next
        let size = CGSize(width: original.width * CGFloat(step) / 10, height: original.height * CGFloat(step) / 10)
        frame = CGRect(x: anchor.x - fractionX * size.width, y: anchor.y - fractionY * size.height,
                       width: size.width, height: size.height)
        constrain(to: visible)
    }

    mutating func move(pointer: CGPoint, fraction: CGPoint, in visible: CGRect) {
        fit(in: visible)
        frame.origin = CGPoint(x: pointer.x - fraction.x * frame.width, y: pointer.y - fraction.y * frame.height)
        constrain(to: visible)
    }

    private mutating func constrain(to visible: CGRect) {
        frame.origin.x = min(max(visible.minX, frame.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(visible.minY, frame.minY), visible.maxY - frame.height)
    }

    /// For near-edge previews keep the entire hit area inside the work area.
    /// When neither side fits, use the compact controls inside the image.
    func detachedRow(in visible: CGRect) -> CGRect? {
        guard showsControls, visible.width >= 156 else { return nil }
        let above = visible.maxY - frame.maxY
        let below = frame.minY - visible.minY
        let side = min(frame.minX - visible.minX, visible.maxX - frame.maxX)
        guard min(above, below, side) < 10, max(above, below) >= 40 else { return nil }
        return CGRect(x: min(max(visible.minX, frame.midX - 78), visible.maxX - 156),
                      y: above >= below ? frame.maxY : frame.minY - 40, width: 156, height: 40)
    }

    static func buttonFrame(for selection: CGRect, avoiding toolbar: CGRect, in visible: CGRect) -> CGRect {
        let size: CGFloat = 32
        let gap: CGFloat = 8
        let options = [
            CGPoint(x: selection.maxX + gap, y: selection.maxY - size),
            CGPoint(x: selection.maxX - size, y: selection.maxY + gap),
            CGPoint(x: selection.minX - gap - size, y: selection.maxY - size),
            CGPoint(x: selection.maxX - size - gap, y: selection.maxY - size - gap)
        ]
        let candidates = options.map {
            CGRect(x: min(visible.maxX - size, max(visible.minX, $0.x)),
                   y: min(visible.maxY - size, max(visible.minY, $0.y)), width: size, height: size)
        }
        return candidates.first { !$0.intersects(selection) && !$0.intersects(toolbar) }
            ?? candidates.first { !$0.intersects(toolbar) } ?? candidates[3]
    }
}

/// Precise wheel deltas and magnification arrive as fractions of a step.
/// Discard an incomplete step on direction changes, a new gesture or a limit.
struct PinZoomAccumulator {
    private var remainder: CGFloat = 0

    mutating func consume(_ steps: CGFloat) -> Int {
        if steps * remainder < 0 { remainder = 0 }
        remainder += steps
        let count = Int(remainder.rounded(.towardZero))
        remainder -= CGFloat(count)
        return count
    }

    mutating func reset() { remainder = 0 }
}
