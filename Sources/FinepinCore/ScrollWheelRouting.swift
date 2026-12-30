import CoreGraphics
import Foundation

struct ScrollWheelTarget: Equatable, Sendable {
    let pid: pid_t
    let windowID: CGWindowID

    /// The first visible foreign surface owns the point. Never turn a
    /// malformed entry or a floating panel into a click-through area.
    static func front(at point: CGPoint, windows: [[String: Any]], excluding ownPID: pid_t,
                      trackingSurface: (pid_t, Int, CGRect) -> Bool) -> Self? {
        for window in windows {
            let pid = window[kCGWindowOwnerPID as String] as? pid_t
            if pid == ownPID || window[kCGWindowIsOnscreen as String] as? Bool == false { continue }
            guard let raw = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: raw) else { return nil }
            guard bounds.contains(point) else { continue }
            guard let alpha = window[kCGWindowAlpha as String] as? CGFloat else { return nil }
            if alpha == 0 { continue }
            guard alpha > 0, let pid, pid > 0, let layer = window[kCGWindowLayer as String] as? Int,
                  let windowID = window[kCGWindowNumber as String] as? CGWindowID,
                  windowID != kCGNullWindowID else { return nil }
            if trackingSurface(pid, layer, bounds) { continue }
            guard layer == 0 else { return nil }
            return Self(pid: pid, windowID: windowID)
        }
        return nil
    }
}

/// Only vertical data crosses the process boundary. Preserve manual wheel
/// units and precision without copying flags, horizontal axes or target IDs.
struct ScrollWheelDelta: Equatable {
    let continuous: Bool
    let pixels: Int32
    let lines: Int32?
    let fixed: Double?
    let phase: Int64
    let momentum: Int64

    var hasMovement: Bool { pixels != 0 || lines != 0 || fixed != 0 }

    var endsGesture: Bool {
        phase == CGScrollPhase.ended.rawValue || phase == CGScrollPhase.cancelled.rawValue
            || momentum == CGMomentumScrollPhase.end.rawValue
    }

    init?(down points: Int) {
        guard points > 0, let amount = Int32(exactly: points) else { return nil }
        continuous = true
        pixels = -amount
        lines = nil
        fixed = nil
        phase = 0
        momentum = 0
    }

    init?(continuous: Bool, pixels: Int64, lines: Int64, fixed: Double, phase: Int64, momentum: Int64) {
        guard fixed.isFinite, let pixels = Int32(exactly: pixels), let lines = Int32(exactly: lines) else { return nil }
        self.continuous = continuous
        self.pixels = pixels
        self.lines = lines
        self.fixed = fixed
        self.phase = phase
        self.momentum = momentum
        guard hasMovement || endsGesture else { return nil }
    }
}

struct ScrollWheelPosition: Equatable, Sendable {
    let value: Double
    let maximum: Double?

    /// Read only the nearest reported scrollbar. If its value is unreadable,
    /// the enclosing document cannot confirm the nested scroller's end.
    static func read<Node>(from hit: Node, parent: (Node) -> Node?, bar: (Node) throws -> Node?,
                           value: (Node) -> Double?, maximum: (Node) -> Double?) rethrows -> Self? {
        var node = hit
        for _ in 0..<64 {
            if let scrollbar = try bar(node) {
                guard let current = value(scrollbar), current.isFinite else { return nil }
                let limit = maximum(scrollbar).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                return Self(value: current, maximum: limit)
            }
            guard let next = parent(node) else { break }
            node = next
        }
        return nil
    }
}

@MainActor
final class ScrollWheel {
    enum Result: Equatable { case posted, ignored, targetLeft, unavailable }

    private final class Focus {
        let target: ScrollWheelTarget
        let point: CGPoint
        var inGesture = false

        init(_ target: ScrollWheelTarget, at point: CGPoint) {
            self.target = target
            self.point = point
        }
    }

    private let area: CGRect
    private let resolve: (CGPoint) -> ScrollWheelTarget?
    private let post: (ScrollWheelTarget, CGPoint, ScrollWheelDelta) -> Bool
    private let read: (ScrollWheelTarget, CGPoint) async -> ScrollWheelPosition?
    private var focus: Focus?
    private var automatic = false
    private var closed = false

    init?(source: PinSource, displayBounds: CGRect, resolve: @escaping (CGPoint) -> ScrollWheelTarget?,
          post: @escaping (ScrollWheelTarget, CGPoint, ScrollWheelDelta) -> Bool,
          read: @escaping (ScrollWheelTarget, CGPoint) async -> ScrollWheelPosition?) {
        guard source.signature != nil, !displayBounds.isEmpty, !displayBounds.isInfinite else { return nil }
        let scale = CGAffineTransform(scaleX: displayBounds.width / source.displaySize.width,
                                      y: displayBounds.height / source.displaySize.height)
        area = source.sourceRect.applying(scale).offsetBy(dx: displayBounds.minX, dy: displayBounds.minY)
        self.resolve = resolve
        self.post = post
        self.read = read
    }

    /// Call once on entry to automatic mode. A missing or replaced target
    /// never causes a subsequent tick to acquire another window.
    func lockAutomatic() -> Bool {
        guard !closed, !automatic else { return false }
        focus = nil
        let center = CGPoint(x: area.midX, y: area.midY)
        guard let target = resolve(center) else { return false }
        automatic = true
        focus = Focus(target, at: center)
        return true
    }

    func unlockAutomatic() {
        automatic = false
        focus = nil
    }

    /// Recheck before committing a match, independently of AX availability.
    /// Once lost, the original lock stays invalid until explicit mode exit.
    func isAutomaticTargetCurrent() -> Bool {
        guard automatic, let focus else { return false }
        return validate(focus)
    }

    func sendAutomatic(points: Int) -> Result {
        guard !closed, automatic, let delta = ScrollWheelDelta(down: points) else { return .ignored }
        guard let focus, validate(focus) else { return .targetLeft }
        return post(focus.target, focus.point, delta) ? .posted : .unavailable
    }

    func forwardManual(at point: CGPoint, delta: ScrollWheelDelta) -> Result {
        guard !closed, !automatic, area.contains(point), delta.lines != nil else { return .ignored }
        // Trackpads often close a gesture with a zero-delta event. It
        // must not initiate a new scroll or change the AX sampling point.
        if !delta.hasMovement {
            guard let focus, focus.inGesture else { return .ignored }
            focus.inGesture = false
            guard resolve(point) == focus.target else { return .ignored }
            return post(focus.target, point, delta) ? .posted : .unavailable
        }
        focus = nil
        guard let target = resolve(point), post(target, point, delta) else { return .unavailable }
        let next = Focus(target, at: point)
        next.inGesture = !delta.endsGesture && (delta.phase != 0 || delta.momentum != 0)
        focus = next
        return .posted
    }

    func position() async -> ScrollWheelPosition? {
        guard let focus, validate(focus) else { return nil }
        let position = await read(focus.target, focus.point)
        guard !Task.isCancelled, validate(focus) else { return nil }
        return position
    }

    private func validate(_ focus: Focus) -> Bool {
        guard self.focus === focus else { return false }
        guard resolve(focus.point) == focus.target else {
            self.focus = nil
            return false
        }
        return true
    }

    func stop() {
        closed = true
        unlockAutomatic()
    }
}
