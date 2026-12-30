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
        let top = min(selection.maxY, visible.maxY)
        let right = min(selection.maxX, visible.maxX)
        let y = max(visible.minY, top - size)
        let x = max(visible.minX, right - size)
        // Clamping a side candidate horizontally would consume the gap or put
        // the button on top of the crop before the opposite side was tried.
        let inside = CGRect(x: max(visible.minX, x - gap), y: max(visible.minY, y - gap), width: size, height: size)
        let candidates = [
            CGRect(x: selection.maxX + gap, y: y, width: size, height: size),
            CGRect(x: selection.minX - gap - size, y: y, width: size, height: size),
            CGRect(x: x, y: selection.maxY + gap, width: size, height: size),
            CGRect(x: x, y: selection.minY - gap - size, width: size, height: size),
            inside
        ]
        if let frame = candidates.first(where: { visible.contains($0) && !$0.intersects(toolbar) }) {
            return frame
        }
        // A fixed toolbar can occupy the preferred corner on the current host.
        let below = CGRect(x: max(visible.minX, x - gap), y: toolbar.minY - gap - size, width: size, height: size)
        if visible.contains(below) { return below }
        let above = CGRect(x: below.minX, y: toolbar.maxY + gap, width: size, height: size)
        return visible.contains(above) ? above : inside
    }

    /// Settle the bar and pin before positioning the style and size controls.
    static func actionFrames(for selection: CGRect, toolbar: CGRect, in visible: CGRect) -> (pin: CGRect, toolbar: CGRect) {
        let pin = buttonFrame(for: selection, avoiding: .null, in: visible)
        guard toolbar.intersects(pin) else { return (pin, toolbar) }
        if let moved = clearing(pin, moving: toolbar, in: visible) { return (pin, moved) }
        return (buttonFrame(for: selection, avoiding: toolbar, in: visible), toolbar)
    }

    static func clearing(_ pin: CGRect, moving rect: CGRect, in visible: CGRect) -> CGRect? {
        let gap: CGFloat = 8
        let options = [
            rect.offsetBy(dx: pin.minX - gap - rect.maxX, dy: 0),
            rect.offsetBy(dx: pin.maxX + gap - rect.minX, dy: 0),
            rect.offsetBy(dx: 0, dy: pin.minY - gap - rect.maxY),
            rect.offsetBy(dx: 0, dy: pin.maxY + gap - rect.minY)
        ]
        return options.first(where: visible.contains)
    }

    static func noticeFrame(width: CGFloat, in visible: CGRect, avoiding controls: [CGRect]) -> CGRect {
        let x = visible.midX - width / 2
        let rows = [visible.maxY - 36, visible.minY + 12]
            + controls.flatMap { [$0.minY - 32, $0.maxY + 8] }
        // A size label can occupy just one end of a row. Try the remaining
        // space before moving the notice next to the style panel's hover help.
        let columns = [x] + controls.flatMap { [$0.maxX + 8, $0.minX - width - 8] }
        for y in rows {
            for left in columns {
                let frame = CGRect(x: left, y: y, width: width, height: 24)
                if visible.contains(frame) && !controls.contains(where: frame.intersects) { return frame }
            }
        }
        return CGRect(x: x, y: visible.maxY - 36, width: width, height: 24)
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
