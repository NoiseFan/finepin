import CoreGraphics
import Foundation

// AppKit coordinates for the test windows. All pointer and strip coordinates
// are Quartz points. Keep the fixture's physical center exposed for its focus check.
struct RecoveryLayout: Equatable {
    let display: CGRect
    let visible: CGRect
    let back: CGRect
    let editorContent: CGRect

    init?(display: CGRect, visible: CGRect, scale: CGFloat, editor: Bool) {
        guard scale == 1, display.origin == .zero, display.width >= 1024, display.height >= 768,
              display.contains(visible), visible.height >= (editor ? 384 : 224) else { return nil }
        let width = min(visible.maxX, display.midX) - visible.minX
        // Recovery spans 368 points plus a 72 point approach. The editor
        // scene spans 480 plus 30 points of exposed cover.
        guard width >= (editor ? 526 : 456) else { return nil }
        let x = floor(visible.minX + width / 2)
        let y = floor(visible.midY)
        self.display = display
        self.visible = visible
        back = CGRect(x: x - 220, y: y - 72, width: 224, height: 144)
        editorContent = CGRect(x: x - 255, y: y - 160, width: 480, height: 320)
    }

    var front: CGRect { back.offsetBy(dx: 144, dy: 0) }
    var strip: CGRect { CGRect(x: back.minX, y: display.height - back.minY - 16, width: 368, height: 16) }

    func point(_ x: CGFloat) -> CGPoint {
        CGPoint(x: back.minX + x, y: display.height - back.maxY + 40)
    }

    func route(from previous: CGPoint?, to target: CGPoint) -> [CGPoint]? {
        func allowed(_ p: CGPoint) -> Bool {
            p.y == point(40).y && p.x.rounded() == p.x && (point(40).x...point(440).x).contains(p.x)
        }
        guard allowed(target) else { return nil }
        guard let previous else { return target == point(440) ? [target] : nil }
        guard allowed(previous) else { return nil }
        if previous == target { return [] }
        let distance = target.x - previous.x
        let count = Int(ceil(abs(distance) / 32))
        return (1...count).map { index in
            CGPoint(x: (previous.x + distance * CGFloat(index) / CGFloat(count)).rounded(), y: target.y)
        }
    }
}

// Both points must see the same adjacent pair in the same order. Only
// the verified grid-over-back state permits an ordering operation.
enum RecoveryOrder {
    case ready, gridAbove, blocked

    static func inspect(back: Int, grid: Int, top: [Int], below: [Int], final: [Int]) -> Self {
        guard back > 0, grid > 0, grid != back, top == final else { return .blocked }
        if top == [back, back], below == [grid, grid] { return .ready }
        if top == [grid, grid], below == [back, back] { return .gridAbove }
        return .blocked
    }
}

// No event APIs here. Each boundary needs two coherent readings per source.
// Counters can change during a guarded operation, never during its idle checks.
enum WindowInputAudit {
    enum Phase: String { case before, between, after }
    struct Blocked: Error { let phase: Phase }

    struct Reading {
        let start: UInt64
        let end: UInt64
        let flags: UInt64
        let leftShift: Bool
        let rightShift: Bool
        let otherKeyDown: Bool
        let buttons: UInt64
        let activity: [UInt32]
        let pointer: CGPoint?
        let coherent: Bool

        var idle: Bool {
            coherent && start <= end && flags & 0x00ff_0000 == 0 && !leftShift && !rightShift
                && !otherKeyDown && buttons == 0 && !activity.isEmpty
                && pointer?.x.isFinite == true && pointer?.y.isFinite == true
        }

        var detail: String {
            "flags=\(flags) shift56=\(leftShift) shift60=\(rightShift) otherKey=\(otherKeyDown)"
                + " buttons=\(buttons) coherent=\(coherent) pointerRead=\(pointer != nil)"
        }
    }

    struct Sample {
        let hid: Reading
        let combined: Reading
        var valid: Bool {
            hid.idle && combined.idle && hid.end <= combined.start && hid.pointer == combined.pointer
        }
        // A fresh picker verifies idle state before the first move. Once a
        // position is known, both samples must still agree with that position.
        func idle(at expected: CGPoint?) -> Bool {
            valid && (expected == nil || hid.pointer == expected)
        }

        var detail: String { "hid={\(hid.detail)} combined={\(combined.detail)}" }
    }

    struct Observation {
        let first: Sample
        let second: Sample

        func valid(original: CGPoint?, after end: UInt64 = 0) -> Bool {
            end < first.hid.start && first.valid && second.valid && first.combined.end < second.hid.start
                && first.hid.activity == second.hid.activity && first.combined.activity == second.combined.activity
                && first.hid.pointer == second.hid.pointer && second.hid.pointer == original
        }
    }

    // The operation includes fixture teardown. A failed stage cannot skip
    // the final audit or enter the next stage. Preserve the first error in logs.
    static func perform(throughEditor: Bool, editor: () throws -> Void, recovery: () throws -> Void,
                        observe: (Phase) -> Observation, log: (String) -> Void = { _ in }) throws {
        let before = observe(.before)
        let original = before.first.hid.pointer
        var last = before.second.combined.end
        var valid = before.valid(original: original)
        let result = Result<Void, Error> {
            guard valid else { throw Blocked(phase: .before) }
            if throughEditor {
                try editor()
                let between = observe(.between)
                valid = between.valid(original: original, after: last)
                guard valid else { throw Blocked(phase: .between) }
                last = between.second.combined.end
            }
            try recovery()
        }
        let end = observe(.after)
        let restored = end.valid(original: original, after: last)
        log("INPUT_END verified=\(valid && restored) pointerRestored=\(original != nil && end.second.combined.pointer == original)")
        if !restored {
            if case .failure(let error) = result {
                log("RECOVERY_FAILURE original=\(error)")
                if let blocked = error as? Blocked { throw blocked }
            }
            throw Blocked(phase: .after)
        }
        try result.get()
    }
}

// Only an attached sheet may authorize a press. Four complete rounds are
// required: three to establish stability and a final one immediately before OK.
struct SheetStability {
    enum Phase { case observing, locked, ready, stop }
    private(set) var phase = Phase.observing
    private(set) var candidate: AlertSurface?
    private(set) var consecutive = 0
    private var last: UInt64?
    static let limit: UInt64 = 6_000_000_000

    mutating func observe(first: AlertSurface?, final: AlertSurface?, sameTarget: Bool, elapsed: UInt64) -> Phase {
        guard phase == .observing || phase == .locked, sameTarget, elapsed <= Self.limit,
              last.map({ elapsed > $0 }) ?? true, let first, first == final,
              candidate == nil || candidate == first else {
            phase = .stop
            return phase
        }
        last = elapsed
        candidate = first
        consecutive += 1
        phase = consecutive == 4 ? .ready : (consecutive == 3 ? .locked : .observing)
        return phase
    }
}

struct AlertSurface: Equatable {
    let pid: pid_t
    let id: CGWindowID
    let layer: Int
    let axBounds: CGRect
    let surfaceBounds: CGRect

    func valid(pickerLayer: Int, scale: CGFloat, previous: Self?) -> Bool {
        pid > 0 && id != 0 && scale == 1 && layer == pickerLayer
            && axBounds.size.width > 0 && axBounds.size.height > 0 && !axBounds.isInfinite
            && [axBounds.minX, axBounds.minY, axBounds.maxX, axBounds.maxY].allSatisfy(\.isFinite)
            && axBounds == surfaceBounds && (previous == nil || previous == self)
    }
}

enum AlertHitPolicy {
    static func exact(app: [Bool], system: [Bool]) -> Bool {
        app.count == 5 && system.count == 5 && app.allSatisfy { $0 } && system.allSatisfy { $0 }
    }

    static func surface(overlay: Int, previous: CGWindowID?, top: [Int], below: [Int], final: [Int]) -> CGWindowID? {
        guard overlay > 0, let first = top.first, first > 0, first != overlay,
              let id = CGWindowID(exactly: first), previous == nil || previous == id,
              top == Array(repeating: first, count: 5), below == Array(repeating: overlay, count: 5),
              final == top else { return nil }
        return id
    }
}

struct CloseStability {
    private(set) var count = 0
    mutating func interrupt() { count = 0 }

    mutating func observe(sent: Bool, frontVisible: Bool, frontOnScreen: Bool,
                          sameBack: Bool, backVisible: Bool, backOnScreen: Bool, elapsed: UInt64) -> Bool {
        let ready = sent && !frontVisible && !frontOnScreen
            && sameBack && backVisible && backOnScreen && elapsed <= 2_000_000_000
        count = ready ? count + 1 : 0
        return count == 2
    }
}

// The public panel help text is set synchronously on confirmation and
// cleared before either result. Never infer progress from elapsed time.
struct WindowCaptureProgress {
    enum Reading: String {
        case absent, empty, original, english, chinese, unexpected, unreadable

        init(text: String) {
            switch text {
            case "": self = .empty
            case "Capturing the selected windows…": self = .english
            case "正在截取所选窗口…": self = .chinese
            default: self = .unexpected
            }
        }

        var idle: Bool { self == .absent || self == .empty || self == .original }
    }

    // Only the original picker retains the pre-click text. Neither the
    // polling history nor the report contains the value.
    struct HelpBaseline {
        private var bytes: [UInt8]?

        mutating func classify(_ text: String, initial: Bool = false) -> Reading {
            let value = Reading(text: text)
            guard value == .unexpected else { return value }
            if initial && bytes == nil { bytes = Array(text.utf8) }
            return bytes?.elementsEqual(text.utf8) == true ? .original : .unexpected
        }

        func matches(_ value: Reading) -> Bool {
            value.idle && (value == .original) == (bytes != nil)
        }
    }

    enum Decision { case observe, close, stop }
    static let limit: UInt64 = 200_000_000
    static let maxReads = 2048
    private(set) var reads = 0
    private var last: UInt64
    private var finished = false
    private let hadOriginal: Bool
    let sent: UInt64

    init?(baseline: Reading, down: UInt64, up: UInt64, sent: UInt64) {
        guard baseline.idle, down < up, up <= sent else { return nil }
        hadOriginal = baseline == .original
        self.sent = sent
        last = sent
    }

    mutating func observe(_ value: Reading, start: UInt64, end: UInt64) -> Decision {
        guard !finished, reads < Self.maxReads, start >= last, end >= start, end - sent < Self.limit else {
            finished = true
            return .stop
        }
        reads += 1
        last = end
        if value.idle && (value == .original) == hadOriginal && reads < Self.maxReads { return .observe }
        finished = true
        return value == .english || value == .chinese ? .close : .stop
    }
}

enum PostConfirmEvidence {
    static func alertText(_ values: [String]) -> (heading: Bool, message: Bool) {
        let heading = "Window Capture Unavailable"
        let message = "Finepin couldn’t capture the selected windows. Click OK to select again."
        return (values.filter { $0 == heading }.count == 1, values.filter { $0 == message }.count == 1)
    }

    static func failureSheet(labels: [String], buttons: Int, ok: Bool, enabled: Bool, pressable: Bool,
                             defaultOK: Bool, appFocus: Bool, systemFocus: Bool) -> Bool {
        let text = alertText(labels)
        return labels.count == 2 && text.heading && text.message && buttons == 1 && ok && enabled
            && pressable && defaultOK && appFocus && systemFocus
    }

    // Each event source must see one down, one up and no other input.
    static func singleClick(_ delta: [Int64]) -> Bool {
        let pair: [Int64] = [1, 1] + Array(repeating: 0, count: 10)
        return delta == pair + pair
    }
}

enum RecoveryTrigger: String {
    case postConfirm = "post-confirm-recovery"
    case shiftVanished = "shift-vanished"

    func acceptsInput(_ delta: [Int64]) -> Bool {
        switch self {
        case .postConfirm: return PostConfirmEvidence.singleClick(delta)
        // PID-directed events must leave both system input sources untouched.
        case .shiftVanished: return delta.count == 24 && delta.allSatisfy { $0 == 0 }
        }
    }
}

enum RecoveryEdge: String {
    case hovered, dimmed, clear, selected, unknown
    enum InvalidStrip: Error { case sizeOrFormat, transparent }

    // In this 368 px strip the rear ends at 224 and the front at 368.
    // Keep 8 px clear of the rear stroke and 36 px clear of the front
    // window's rounded bottom-right corner. The stamp ends at column 203.
    private static let frontStart = 232

    // Each 100-column run is outside the overlap. At 1x the green stroke is
    // continuous, the yellow candidate alternates six on, four off. Check the
    // frozen blue/magenta interiors too, so a blank frame cannot prove clearing.
    static func read(_ image: CGImage, requireMarker: Bool = false, gridOnly: Bool = false) throws -> [Self] {
        let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard image.width == 368, image.height == 16, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 368, height: 16, bitsPerComponent: 8,
                                      bytesPerRow: 368 * 4, space: space, bitmapInfo: format),
              let data = context.data else {
            throw InvalidStrip.sizeOrFormat
        }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: 368, height: 16))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        defer { withExtendedLifetime(context) {} }
        guard (0..<(368 * 16)).allSatisfy({ pixels[4 * $0 + 3] == 255 }) else {
            throw InvalidStrip.transparent
        }
        var markerOK = true
        if requireMarker {
            // The cyan stamp is in the overlap. Require its full 24x8 area
            // plus the enclosing magenta field in this very same frame.
            for y in 3...12 {
                for x in 179...204 {
                    let p = pixels + 4 * (y * 368 + x)
                    let cyan = (180..<204).contains(x) && (4..<12).contains(y)
                    let correct = cyan ? (p[0] <= 8 && p[1] >= 247) : (p[0] >= 247 && p[1] <= 8)
                    if !correct || p[2] < 247 { markerOK = false }
                }
            }
        }
        var observed: [Self] = [20, frontStart].map { start in
            var green = 0
            var yellow = [Bool]()
            var dimmed = 0
            var unoutlined = 0
            for x in start..<(start + 100) {
                let inside = pixels + (2 * 368 + x) * 4
                let edge = pixels + (15 * 368 + x) * 4
                guard inside[3] == 255, edge[3] == 255, inside[1] < 85,
                      start == 20 ? inside[0] < 85 : inside[0] > 75 else { return .unknown }
                if (75...190).contains(inside[2]) { dimmed += 1 }
                else if inside[2] < 215 { return .unknown }
                if (0..<3).allSatisfy({ abs(Int(edge[$0]) - Int(inside[$0])) <= 1 }) {
                    unoutlined += 1
                }
                let r = Int(edge[0]), g = Int(edge[1]), b = Int(edge[2])
                if g > 120 && g > r + 50 && g > b + 30 { green += 1 }
                yellow.append(r > 170 && g > 120 && b < 115)
            }
            // Hover over our normal full-screen grid exposes both windows
            // without either edge. No grid result is accepted at a target.
            if gridOnly {
                return unoutlined == 100 && dimmed == 0 && green == 0 && !yellow.contains(true) ? .clear : .unknown
            }
            if dimmed == 0 && green == 100 { return .selected }
            if dimmed == 100 && green == 0 && unoutlined == 100 { return .dimmed }

            if dimmed == 0 && green == 0 && unoutlined == 40 {
                for phase in 0..<10 where yellow.indices.allSatisfy({ yellow[$0] == (($0 + phase) % 10 < 6) }) {
                    return .hovered
                }
            }
            return .unknown
        }
        if !markerOK { observed = [.unknown, .unknown] }
        return observed
    }
}
