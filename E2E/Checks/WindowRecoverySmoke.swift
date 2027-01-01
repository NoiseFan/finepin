import CoreGraphics
import Foundation

// Compile only with WindowRecoveryPolicy.swift. No app, event APIs or native reader.
@main
enum WindowRecoverySmoke {
    typealias Audit = WindowInputAudit
    enum Failure: Error { case cleanup, image }

    static func main() {
        var positives = 0, negatives = 0, failures = 0
        func check(_ label: String, _ accepted: Bool, expected: Bool = false) {
            if expected { positives += 1 } else { negatives += 1 }
            if accepted != expected {
                print("FAIL \(label) expected=\(expected) actual=\(accepted)")
                failures += 1
            }
        }

        for width in [1024, 1440, 1920, 3840] {
            let display = CGRect(x: 0, y: 0, width: width, height: width == 3840 ? 2160 : 768)
            let visible = display.insetBy(dx: 26, dy: 39)
            guard let layout = RecoveryLayout(display: display, visible: visible, scale: 1, editor: false) else {
                check("layout-\(width)", false, expected: true)
                continue
            }
            let overlap = layout.point(184)
            let local = CGPoint(x: overlap.x, y: display.height - overlap.y)
            check("overlap", layout.back.contains(local) && layout.front.contains(local)
                  && layout.strip.size == CGSize(width: 368, height: 16)
                  && layout.strip.maxY == display.height - layout.back.minY
                  && layout.point(440).x < display.midX && visible.contains(layout.back.union(layout.front)), expected: true)
            check("editor", RecoveryLayout(display: display, visible: visible, scale: 1, editor: true) != nil,
                  expected: width > 1024)
            check("retina", RecoveryLayout(display: display, visible: visible, scale: 2, editor: false) != nil)
            check("dock", RecoveryLayout(display: display, visible: .zero, scale: 1, editor: false) != nil)
            for x in [39.0, 80.5, 441.0] { check("outside", layout.route(from: overlap, to: layout.point(x)) != nil) }
            check("wrong-origin", layout.route(from: nil, to: overlap) != nil)
            let path = layout.route(from: layout.point(440), to: overlap) ?? []
            check("bounded-path", path.last == overlap && path.count == 8
                  && zip(path, path.dropFirst()).allSatisfy { $0.x - $1.x == 32 && $0.y == $1.y }, expected: true)
        }

        // Two points, three reads, four possible outcomes per read.
        // An opaque third ID, no hit, mixed order or a change all refuse.
        let back = 11, grid = 27
        let ids = [back, grid, 0, 47]
        var ready = 0, restore = 0
        for sample in 0..<4096 {
            let hits = (0..<6).map { ids[(sample >> (2 * $0)) & 3] }
            let result = RecoveryOrder.inspect(back: back, grid: grid, top: Array(hits[0...1]),
                                               below: Array(hits[2...3]), final: Array(hits[4...5]))
            if result == .ready { ready += 1 }
            if result == .gridAbove { restore += 1 }
            if hits == [grid, grid, back, back, grid, grid] {
                check("restore-verified-pair", result == .gridAbove, expected: true)
            } else if hits == [back, back, grid, grid, back, back] {
                check("preserve-verified-order", result == .ready, expected: true)
            } else {
                check("refuse-ambiguous-pair-\(sample)", result != .blocked)
            }
        }
        check("only-one-restore", ready == 1 && restore == 1, expected: true)
        for (b, g) in [(0, grid), (back, 0), (back, back), (-1, grid)] {
            check("invalid-identity", RecoveryOrder.inspect(back: b, grid: g, top: [g, g],
                                                          below: [b, b], final: [g, g]) != .blocked)
        }
        check("one-point-only", RecoveryOrder.inspect(back: back, grid: grid, top: [grid],
                                                     below: [back], final: [grid]) != .blocked)
        print("RECOVERY_ORDER inputs=4096 ready=\(ready) reorder=\(restore)")

        let original = CGPoint(x: 12, y: 50)
        var clock: UInt64 = 0
        func reading(_ i: Int, _ defect: Int) -> Audit.Reading {
            let start = clock + UInt64(i * 10 + 1)
            return .init(start: start, end: defect == 9 ? start - 1 : start + 1,
                         flags: defect == 0 ? 0x20020000 : 0x20000000,
                         leftShift: defect == 1, rightShift: defect == 2, otherKeyDown: defect == 3,
                         buttons: defect == 4 ? 1 : 0, activity: defect == 5 ? [1, 2] : [1, 0],
                         pointer: defect == 6 ? nil : (defect == 7 ? .zero : original), coherent: defect != 8)
        }
        func observation(_ index: Int = -1, _ defect: Int = -1) -> Audit.Observation {
            clock += 100
            let r = (0..<4).map { reading($0, index == $0 || index == 4 ? defect : -1) }
            return .init(first: .init(hid: r[0], combined: r[1]), second: .init(hid: r[2], combined: r[3]))
        }
        for phase in [Audit.Phase.before, .between, .after] {
            for index in 0...4 {
                for defect in 0..<10 where index != 4 || (defect == 7 && phase != .before) {
                    var steps = [String]()
                    var rejected: Audit.Phase?
                    do {
                        try Audit.perform(throughEditor: true, editor: { steps.append("editor") },
                                          recovery: { steps.append("retry") }) { current in
                            steps.append(current.rawValue)
                            return current == phase ? observation(index, defect) : observation()
                        }
                    } catch let error as Audit.Blocked { rejected = error.phase }
                    catch {}
                    let expected = phase == .before ? ["before", "after"]
                        : phase == .between ? ["before", "editor", "between", "after"]
                        : ["before", "editor", "between", "retry", "after"]
                    check("input-\(phase)-\(index)-\(defect)", rejected != phase || steps != expected)
                }
            }
        }
        let fresh = observation().first
        check("idle-before-first-move", fresh.idle(at: nil), expected: true)
        check("idle-after-move", fresh.idle(at: original), expected: true)
        check("drift-after-move", fresh.idle(at: .zero))
        check("foreign-move", observation(1, 7).first.idle(at: nil))
        let stale = observation()
        check("stale-input", stale.valid(original: original, after: stale.second.combined.end))
        for scenario in 0..<4 {
            var stages = [String]()
            let result = Result {
                try Audit.perform(throughEditor: scenario != 0, editor: {
                    stages.append("editor")
                    if scenario == 2 { throw Failure.cleanup }
                }, recovery: {
                    stages.append("retry")
                    if scenario == 3 { throw Failure.cleanup }
                }) { phase in stages.append(phase.rawValue); return observation() }
            }
            let pass = (try? result.get()) != nil
            check("cleanup-\(scenario)", pass, expected: scenario < 2)
            check("stages-\(scenario)", stages.last == "after" && stages.contains("retry") == (scenario != 2)
                  && stages.contains("between") == (scenario == 1 || scenario == 3), expected: true)
        }

        let pair: [Int64] = [1, 1] + Array(repeating: 0, count: 10)
        let click = pair + pair
        check("single-click", PostConfirmEvidence.singleClick(click), expected: true)
        for i in click.indices {
            var bad = click
            bad[i] += 1
            check("extra-input-\(i)", PostConfirmEvidence.singleClick(bad))
            if click[i] != 0 {
                bad[i] = 0
                check("missing-input-\(i)", PostConfirmEvidence.singleClick(bad))
            }
        }
        typealias Progress = WindowCaptureProgress
        let english = Progress.Reading(text: "Capturing the selected windows\u{2026}")
        let chinese = Progress.Reading(text: "正在截取所选窗口\u{2026}")
        check("exact-en", english == .english, expected: true)
        check("exact-zh", chinese == .chinese, expected: true)
        for text in ["Capturing the selected windows...", "Capturing the selected windows",
                     "capturing the selected windows…", "Capturing the selected windows… ",
                     "正在截取所选窗口...", "正在截取所选窗口", "正在截取所选窗口…\n", "capture.window.inProgress"] {
            check("unrecognized-help", Progress.Reading(text: text) != .unexpected)
        }
        // Only state tags enter the trace. Equal Unicode strings with
        // different UTF-8 representations are not the same raw AXHelp.
        var help = Progress.HelpBaseline()
        let known = "fixture-\u{e9}"
        let recorded = help.classify(known, initial: true)
        check("nonempty-original", recorded == .original, expected: true)
        check("nonempty-reread", help.matches(help.classify(known)), expected: true)
        for other in ["fixture-e\u{301}", known + " ", "", "different", english.rawValue] {
            check("changed-help", help.matches(help.classify(other)))
        }
        for state in [Progress.Reading.absent, .empty, .unreadable, .unexpected, english, chinese] {
            check("not-restored", help.matches(state))
        }
        check("masked-log", recorded.rawValue == "original", expected: true)
        check("original-preserved", help.matches(help.classify(known)), expected: true)
        var missing = Progress.HelpBaseline()
        check("late-help", missing.matches(missing.classify(known)))
        let sent: UInt64 = 30_000_000
        let limit = sent + Progress.limit
        func freshProgress(_ start: Progress.Reading = .absent) -> Progress? {
            Progress(baseline: start, down: 1, up: sent - 1, sent: sent)
        }
        for baseline in [Progress.Reading.english, .chinese, .unexpected, .unreadable] {
            check("preexisting-or-unreadable", freshProgress(baseline) != nil)
            check("not-cleared", baseline.idle)
        }
        check("reversed-gesture", Progress(baseline: .empty, down: sent, up: sent - 1, sent: sent) != nil)
        check("up-not-sent", Progress(baseline: .empty, down: 1, up: sent + 1, sent: sent) != nil)
        for marker in [english, chinese] {
            for baseline in [Progress.Reading.absent, .empty, recorded] {
                guard var delayed = freshProgress(baseline), var immediate = freshProgress(baseline) else {
                    check("initial-idle", false, expected: true)
                    continue
                }
                check("immediate", immediate.observe(marker, start: sent, end: sent + 500) == .close, expected: true)
                check("no-second-close", immediate.observe(marker, start: sent + 600, end: sent + 700) != .stop)
                // Reproduce BFlow's late mouse-up delivery using only synthetic reads.
                for lag: UInt64 in [5_640_000, 10_086_000, 13_417_000] {
                    check("no-confirmation-yet", delayed.observe(baseline, start: sent + lag,
                                                               end: sent + lag + 1) == .observe, expected: true)
                }
                check("confirmed-only", delayed.observe(marker, start: sent + 14_000_000,
                                                        end: sent + 14_001_000) == .close, expected: true)
                check("duplicate-marker", delayed.observe(marker, start: sent + 15_000_000,
                                                         end: sent + 15_001_000) != .stop)
            }
            for (start, end) in [(sent-1, sent+1), (sent+2, sent+1), (limit-1, limit), (limit, limit+1)] {
                var gate = freshProgress()
                check("outside-deadline", gate?.observe(marker, start: start, end: end) != .stop)
            }
            var last = freshProgress()
            check("last-in-bound", last?.observe(marker, start: limit-2, end: limit-1) == .close, expected: true)
            for bad in [Progress.Reading.unreadable, .unexpected] {
                var gate = freshProgress()
                check("invalid-read", gate?.observe(bad, start: sent+1, end: sent+2) != .stop)
                check("no-retry-after-error", gate?.observe(marker, start: sent+3, end: sent+4) != .stop)
            }
        }
        for change in [Progress.Reading.absent, .empty, .unreadable, .unexpected] {
            var gate = freshProgress(recorded)
            check("lost-original", gate?.observe(change, start: sent, end: sent+1) != .stop)
            check("no-late-confirmation", gate?.observe(english, start: sent+2, end: sent+3) != .stop)
        }
        var exhausted = freshProgress()
        var noClose = true
        for i in 1...Progress.maxReads {
            let t = sent + UInt64(i)
            let decision = exhausted?.observe(.absent, start: t, end: t+1)
            noClose = noClose && decision == (i == Progress.maxReads ? .stop : .observe)
        }
        check("bounded-idle-poll", noClose, expected: true)
        check("late-after-exhaustion", exhausted?.observe(english, start: limit-2, end: limit-1) != .stop)
        var oldHelp = freshProgress()
        _ = oldHelp?.observe(.empty, start: sent, end: sent + 5)
        check("stale-positive", oldHelp?.observe(english, start: sent + 4, end: sent + 6) != .stop)

        let heading = "Window Capture Unavailable"
        let message = "Finepin couldn’t capture the selected windows. Click OK to select again."
        let obsolete = "A selected window is no longer available. Finepin cleared the window group and returned to selection."
        for labels in [[heading, message], [heading, obsolete], [heading], [message], [heading, message, heading], [heading, "other"]] {
            let result = PostConfirmEvidence.alertText(labels)
            check("specific-alert", result.heading && result.message, expected: labels == [heading, message])
        }
        var close = CloseStability()
        func closed(_ fault: Int = -1) -> Bool {
            close.observe(sent: fault != 0, frontVisible: fault == 1, frontOnScreen: fault == 2,
                          sameBack: fault != 3, backVisible: fault != 4, backOnScreen: fault != 5,
                          elapsed: fault == 6 ? 2_000_000_001 : 30)
        }
        for i in 0...6 {
            check("single-observation", closed())
            check("invalid-close", closed(i))
        }
        check("first", closed())
        close.interrupt()
        check("interrupted", closed())
        check("two-stable", closed(), expected: true)
        let top = Array(repeating: 2, count: 5), below = Array(repeating: 1, count: 5)
        for i in -1...14 {
            var a = [top, below, top]
            if i >= 0 { a[i / 5][i % 5] = 3 }
            check("five-points-\(i)", AlertHitPolicy.surface(overlay: 1, previous: 2, top: a[0], below: a[1],
                                                          final: a[2]) != nil, expected: i == -1)
        }
        check("changed-alert", AlertHitPolicy.surface(overlay: 1, previous: 3, top: top, below: below, final: top) != nil)
        check("picker", AlertHitPolicy.surface(overlay: 2, previous: 2, top: top, below: top, final: top) != nil)
        for labels in [[heading, message], [message, heading], [heading], [message], [heading, "other"],
                       [heading, obsolete], [obsolete, heading], [heading, message, "extra"], [heading, heading], [message, message]] {
            for mask in 0..<64 {
                for count in 0...2 {
                    let allowed = PostConfirmEvidence.failureSheet(labels: labels, buttons: count,
                        ok: mask & 1 != 0, enabled: mask & 2 != 0, pressable: mask & 4 != 0,
                        defaultOK: mask & 8 != 0, appFocus: mask & 16 != 0, systemFocus: mask & 32 != 0)
                    let exact = labels == [heading, message] || labels == [message, heading]
                    check("sheet-controls", allowed, expected: exact && count == 1 && mask == 63)
                }
            }
        }
        for (x, y) in [(42, 59), (1790, 995)] {
            let ax = CGRect(x: x, y: y, width: 260, height: 170)
            func surface(_ bounds: CGRect, level: Int = 1000, id: CGWindowID = 42,
                         pid: pid_t = 37, sheet: CGRect? = nil) -> AlertSurface {
                AlertSurface(pid: pid, id: id, layer: level, axBounds: sheet ?? ax, surfaceBounds: bounds)
            }
            func valid(_ value: AlertSurface, scale: CGFloat = 1, previous: AlertSurface? = nil) -> Bool {
                value.valid(pickerLayer: 1000, scale: scale, previous: previous)
            }
            let good = surface(ax)
            check("sheet-initial", valid(good), expected: true)
            check("sheet-stable", valid(good, previous: good), expected: true)
            for layer in [0,999,1001,1002] { check("wrong-layer", valid(surface(ax, level: layer))) }
            for d in [-1.0, -0.5, 0.5, 1.0] {
                check("sheet-shift-x", valid(surface(ax.offsetBy(dx: d, dy: 0))))
                check("sheet-shift-y", valid(surface(ax.offsetBy(dx: 0, dy: d))))
            }
            for rect in [ax.insetBy(dx: -13, dy: -12), ax.insetBy(dx: -18, dy: -17), ax.insetBy(dx: 1, dy: 1),
                         .zero, .infinite] {
                check("not-same-sheet-bounds", valid(surface(rect)))
            }
            check("not-1x", valid(good, scale: 2))
            check("invalid-id", valid(surface(ax, id: 0)))
            check("invalid-pid", valid(surface(ax, pid: 0)))
            let moved = ax.offsetBy(dx: 1, dy: 1)
            let faults: [AlertSurface?] = [nil, surface(ax, level: 1001), surface(ax, id: 7),
                                           surface(ax, pid: 8), surface(moved, sheet: moved)]
            var state = SheetStability()
            for round in 1...4 {
                let timestamp = UInt64(round) * 100_000_000
                let expected: SheetStability.Phase = round < 3 ? .observing : (round == 3 ? .locked : .ready)
                for fault in faults {
                    if let fault { check("surface-switched", valid(fault, previous: good)) }
                    var changed = state
                    let blocked = changed.observe(first: good, final: fault, sameTarget: true, elapsed: timestamp)
                    check("lost-order-\(round)", blocked != .stop)
                    check("terminal-\(round)", changed.observe(first: good, final: good, sameTarget: true,
                                                            elapsed: timestamp + 1) != .stop)
                    if round > 1 {
                        var swapped = state
                        check("replaced-\(round)", swapped.observe(first: fault, final: fault, sameTarget: true,
                                                                 elapsed: timestamp) != .stop)
                    }
                }
                var replaced = state
                check("button-replaced", replaced.observe(first: good, final: good, sameTarget: false,
                                                        elapsed: timestamp) != .stop)
                var late = state
                check("timeout", late.observe(first: good, final: good, sameTarget: true,
                                             elapsed: SheetStability.limit + 1) != .stop)
                check("round-\(round)", state.observe(first: good, final: good, sameTarget: true,
                                                     elapsed: timestamp) == expected, expected: true)
            }
            check("never-repeat", state.observe(first: good, final: good, sameTarget: true, elapsed: 500_000_000) != .stop)
            var stale = SheetStability()
            _ = stale.observe(first: good, final: good, sameTarget: true, elapsed: 100)
            check("reused-sample", stale.observe(first: good, final: good, sameTarget: true, elapsed: 100) != .stop)
        }
        for mask in 0..<1024 {
            let hits = (0..<10).map { mask & (1 << $0) != 0 }
            let accepted = AlertHitPolicy.exact(app: Array(hits.prefix(5)), system: Array(hits.suffix(5)))
            check("five-exact-dual-\(mask)", accepted, expected: mask == 1023)
        }
        check("short-hits", AlertHitPolicy.exact(app: [true], system: [true]))
        check("empty-hits", AlertHitPolicy.exact(app: [], system: []))

        do {
            for phase in 0..<10 {
                for mode in 0...2 {
                    let want: [RecoveryEdge] = [[.clear, .clear], [.dimmed, .hovered], [.hovered, .dimmed]][mode]
                    for fault in -1...4 where fault != 1 || mode == 1 {
                        let band = try strip(mode: mode, phase: phase, fault: fault)
                        let observed = try? RecoveryEdge.read(band, requireMarker: mode == 1, gridOnly: mode == 0)
                        check("strip-\(phase)-\(mode)-\(fault)", observed == want, expected: fault == -1)
                    }
                }
            }
        } catch { check("strip-fixture", false, expected: true) }
        print("RECOVERY_POLICY positives=\(positives) negatives=\(negatives) failures=\(failures)")
        if failures != 0 { exit(1) }
    }

    static func strip(mode: Int, phase: Int, fault: Int) throws -> CGImage {
        var bytes = [UInt8](repeating: 255, count: 368 * 16 * 4)
        for y in 0..<16 {
            for x in 0..<368 {
                let front = x >= 144
                let active = mode == (front ? 1 : 2)
                let b: UInt8 = active || mode == 0 ? 255 : 102
                var color: [UInt8] = [front ? b : 0, 0, b, 255]
                if active && y == 15 && (x + phase) % 10 < 6 { color = [255, 214, 0, 255] }
                if (180..<204).contains(x), (4..<12).contains(y) { color = [0, b, b, 255] }
                if fault == 0 && x == 28 && y == 15 { color = [0, 220, 0, 255] }
                if fault == 1 && x == 183 && y == 9 { color = [255, 0, 255, 255] }
                if fault == 2 && x == 236 && y == 2 { color = [0, 0, 0, 255] }
                if fault == 3 && x == 120 && y == 5 { color = [0, 0, 0, 0] }
                if fault == 4 && x == 234 && y == 15 { color = [0, 0, 0, 255] }
                let i = (y * 368 + x) * 4
                bytes[i..<(i + 4)] = color[...]
            }
        }
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let provider = CGDataProvider(data: Data(bytes) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: 368, height: 16, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 368 * 4,
                                  space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { throw Failure.image }
        return image
    }
}
