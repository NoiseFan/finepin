import CoreGraphics
import Foundation

/// Selection geometry and its locked ratio stay in AppKit points. Only
/// bitmap consumers need to convert the resulting rectangle to pixels.
struct SelectionSize {
    enum Axis { case width, height }

    // The smallest positive entry that can be shown at two decimal places.
    private static let minimumPoints: CGFloat = 0.01

    private(set) var lockedSize: CGSize?
    private(set) var frozenPoints: CGSize?

    mutating func toggleLock(for points: CGSize) {
        guard frozenPoints == nil, points.width.isFinite, points.height.isFinite,
              points.width > 0, points.height > 0 else { return }
        lockedSize = lockedSize == nil ? points : nil
    }

    mutating func setFrozenPoints(_ points: CGSize?) {
        if frozenPoints == nil || points == nil { frozenPoints = points }
    }

    static func pointText(_ points: CGFloat, locale: Locale = .current) -> String {
        let digits = Double(points).formatted(.number.locale(Locale(identifier: "en_US_POSIX"))
            .grouping(.never).precision(.fractionLength(0...2)))
        return digits.replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
    }

    static func pointValue(_ text: String, locale: Locale = .current) -> CGFloat? {
        let decimal = locale.decimalSeparator ?? "."
        let input = decimal == "." ? text : text.replacingOccurrences(of: decimal, with: ".")
        let parts = input.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let value = Double(input), value >= minimumPoints, value < Double(Int.max) else { return nil }
        return CGFloat(value)
    }

    // Returning through a field must never round a restored crop to the
    // displayed precision, even when the same number was pasted with zeros.
    static func changedPoints(_ text: String, from original: CGFloat, locale: Locale = .current) -> CGFloat? {
        guard let value = pointValue(text, locale: locale), value != original,
              value != pointValue(pointText(original, locale: locale), locale: locale) else { return nil }
        return value
    }

    // Scaling and subtracting a pixel origin can leave an exact tie a few
    // floating-point steps away from the half. Keep the caller's tie rule.
    private static func snapHalf(_ value: CGFloat, precision: CGFloat) -> CGFloat {
        let half = floor(value) + 0.5
        return abs(value - half) <= 2 * precision ? half : value
    }

    private static func wholePoints(_ size: CGSize, in bounds: CGRect) -> CGSize {
        CGSize(width: min(floor(bounds.width), max(1, size.width.rounded())),
               height: min(floor(bounds.height), max(1, size.height.rounded())))
    }

    // Round the extent, not the two edges.
    static func rounded(_ rect: CGRect, anchor: CGPoint, in bounds: CGRect) -> CGRect {
        let size = wholePoints(rect.size, in: bounds)
        let width = size.width, height = size.height
        let x = rect.minX + (rect.width - width) * anchor.x
        let y = rect.minY + (rect.height - height) * anchor.y
        return CGRect(x: max(bounds.minX, min(x, bounds.maxX - width)),
                      y: max(bounds.minY, min(y, bounds.maxY - height)),
                      width: width, height: height)
    }

    // Keep a new or moved selection on the pixel grid without enlarging its crop.
    static func aligned(_ rect: CGRect, in bounds: CGRect, image: CGSize, from start: CGPoint = .zero) -> CGRect {
        guard rect.width == rect.width.rounded(), rect.height == rect.height.rounded() else { return rect }
        // Round displacement from the original pixel. A half-pixel tie must
        // be reversible when the same edge is dragged back to its old size.
        func origin(_ value: CGFloat, _ initial: CGFloat, _ edge: CGFloat, _ scale: CGFloat) -> CGFloat {
            let base = ((initial - edge) * scale).rounded()
            let pixel = (value - edge) * scale
            let delta = snapHalf(pixel - base, precision: max(pixel.ulp, base.ulp))
            return edge + (base + delta.rounded(.toNearestOrEven)) / scale
        }
        let x = origin(rect.minX, start.x, bounds.minX, image.width / bounds.width)
        let y = origin(rect.minY, start.y, bounds.minY, image.height / bounds.height)
        return CGRect(x: min(bounds.maxX - rect.width, x), y: min(bounds.maxY - rect.height, y),
                      width: rect.width, height: rect.height)
    }

    struct Adjustment {
        let selection: CGRect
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
        guard frozenPoints == nil, pixels != nil else { return nil }
        let handle = handle(at: point, in: selection)
        guard handle != nil || (!toolActive && selection.contains(point)) else { return nil }
        return Adjustment(selection: selection, start: point, handle: handle)
    }

    func adjusted(_ adjustment: Adjustment, to point: CGPoint, in bounds: CGRect, image: CGSize,
                  committing: Bool = false) -> CGRect? {
        let rect = adjustment.selection
        guard frozenPoints == nil, !bounds.isEmpty, !rect.isEmpty, image.width > 0, image.height > 0,
              point.x.isFinite, point.y.isFinite else { return nil }
        if point == adjustment.start { return rect }
        let dx = point.x - adjustment.start.x
        let dy = point.y - adjustment.start.y
        guard let handle = adjustment.handle else {
            let moved = CGRect(x: max(bounds.minX, min(rect.minX + dx, bounds.maxX - rect.width)),
                               y: max(bounds.minY, min(rect.minY + dy, bounds.maxY - rect.height)),
                               width: rect.width, height: rect.height)
            return committing ? Self.aligned(moved, in: bounds, image: image, from: rect.origin) : moved
        }

        // A corner fixes its opposite corner. A side fixes the opposite
        // midpoint, so the orthogonal axis grows equally in both directions.
        let unit = handle.point(in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let anchor = CGPoint(x: rect.minX + rect.width * (1 - unit.x),
                             y: rect.minY + rect.height * (1 - unit.y))
        func room(_ fixed: CGFloat, _ toward: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
            if toward == 0.5 { return 2 * min(fixed - lower, upper - fixed) }
            return toward == 0 ? fixed - lower : upper - fixed
        }
        let maxWidth = room(anchor.x, unit.x, bounds.minX, bounds.maxX)
        let maxHeight = room(anchor.y, unit.y, bounds.minY, bounds.maxY)
        let dw = dx * (2 * unit.x - 1)
        let dh = dy * (2 * unit.y - 1)
        let minWidth = min(rect.width, max(Self.minimumPoints, bounds.width / image.width))
        let minHeight = min(rect.height, max(Self.minimumPoints, bounds.height / image.height))
        let size: CGSize
        if let lockedSize {
            let useWidth = unit.y == 0.5 || (unit.x != 0.5 && abs(dw / rect.width) >= abs(dh / rect.height))
            let requested = useWidth ? (rect.width + dw) / lockedSize.width : (rect.height + dh) / lockedSize.height
            let factor = min(max(requested, minWidth / lockedSize.width, minHeight / lockedSize.height),
                             maxWidth / lockedSize.width, maxHeight / lockedSize.height)
            let width = lockedSize.width * factor
            let height = lockedSize.height * factor
            size = committing ? CGSize(width: Self.snapHalf(width, precision: width.ulp),
                                       height: Self.snapHalf(height, precision: height.ulp))
                              : CGSize(width: width, height: height)
        } else {
            size = CGSize(width: min(maxWidth, max(minWidth, rect.width + dw)),
                          height: min(maxHeight, max(minHeight, rect.height + dh)))
        }
        let next = CGRect(x: anchor.x - size.width * (1 - unit.x), y: anchor.y - size.height * (1 - unit.y),
                          width: size.width, height: size.height)
        guard committing, next != rect else { return next }
        let committed = Self.wholePoints(size, in: bounds)
        guard let old = Self.pixels(for: rect, in: bounds, image: image),
              let new = Self.pixels(for: CGRect(origin: bounds.origin, size: committed),
                                   in: bounds, image: image) else { return nil }
        // Match the same pixel edge or midpoint before and after each resize.
        // Rounding each gesture's displacement instead would accumulate ties.
        let x = old.minX + floor(old.width * (1 - unit.x)) - floor(new.width * (1 - unit.x))
        let y = image.height - old.maxY + floor(old.height * (1 - unit.y)) - floor(new.height * (1 - unit.y))
        let origin = CGPoint(x: bounds.minX + max(0, min(x, image.width - new.width)) * bounds.width / image.width,
                             y: bounds.minY + max(0, min(y, image.height - new.height)) * bounds.height / image.height)
        return CGRect(origin: origin, size: committed)
    }

    /// Edits keep the lower left fixed unless the new extent needs more room.
    func resizing(_ selection: CGRect, axis: Axis, value: CGFloat, in bounds: CGRect) -> CGRect? {
        guard frozenPoints == nil, value.isFinite, value >= Self.minimumPoints,
              !selection.isEmpty, !bounds.isEmpty else { return nil }
        var size = selection.size
        if let lockedSize {
            let basis = axis == .width ? lockedSize.width : lockedSize.height
            let requested = value / basis
            let factor = min(requested, bounds.width / lockedSize.width, bounds.height / lockedSize.height)
            func scaled(_ length: CGFloat) -> CGFloat {
                // Preserve even a one-ulp difference in the user's input.
                if length == basis && factor == requested { return value }
                let result = length * factor
                return Self.snapHalf(result, precision: result.ulp)
            }
            size = CGSize(width: scaled(lockedSize.width), height: scaled(lockedSize.height))
        } else if axis == .width {
            size.width = min(value, bounds.width)
        } else {
            size.height = min(value, bounds.height)
        }
        guard size.width >= Self.minimumPoints, size.height >= Self.minimumPoints else { return nil }
        return Self.rounded(CGRect(origin: selection.origin, size: size), anchor: .zero, in: bounds)
    }

    static func points(for pixels: CGRect, in bounds: CGRect, image: CGSize) -> CGRect {
        let x = bounds.width / image.width
        let y = bounds.height / image.height
        return CGRect(x: bounds.minX + pixels.minX * x, y: bounds.maxY - pixels.maxY * y,
                      width: pixels.width * x, height: pixels.height * y)
    }

    // An odd point length at 1.5x covers a final half pixel. Recover the
    // whole-point size only if it reproduces the exact stored pixel region.
    static func restored(from crop: CGRect, in bounds: CGRect, image: CGSize) -> CGRect {
        let rect = points(for: crop, in: bounds, image: image)
        let candidate = CGRect(origin: rect.origin, size: CGSize(width: floor(rect.width), height: floor(rect.height)))
        return pixels(for: candidate, in: bounds, image: image) == crop ? candidate : rect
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
