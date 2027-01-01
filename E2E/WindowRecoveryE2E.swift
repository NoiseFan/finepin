import AppKit
import ApplicationServices

@MainActor
enum WindowRecoveryE2E {
    static func run(appURL: URL, throughEditor: Bool, trigger: RecoveryTrigger = .postConfirm) throws {
        guard #available(macOS 15.2, *),
              ProcessInfo.processInfo.environment["FINEPIN_AUTHORIZED_FIXTURE_DESKTOP"] == "1",
              CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess() else {
            throw RunnerError.desktopBlocked("window-recovery requires=macOS-15.2,authorized-desktop,runner-recording,post-events")
        }
        try StatusItemMenuE2E.requireDesktop()
        guard NSScreen.screens.count == 1, let screen = NSScreen.screens.first,
              let layout = RecoveryLayout(display: screen.frame, visible: screen.visibleFrame,
                                          scale: screen.backingScaleFactor, editor: throughEditor) else {
            throw RunnerError.desktopBlocked("window-recovery requires=single-1x-display,visible-left-fixture-area")
        }
        // The shared AX readers can set a process-wide timeout when reading
        // system focus. Reset it on both exits of each isolated stage.
        func stage(_ name: String, _ body: () throws -> Void) throws {
            print("STEP_START name=\(name)")
            try withCleanup("system-AX-timeout stage=\(name)", body) {
                AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0) == .success
            }
            print("STEP_PASS name=\(name)")
        }
        do {
            try WindowInputAudit.perform(throughEditor: throughEditor, editor: {
                try stage("complete-image-editor") { try WindowSavePNGE2E.run(appURL: appURL, editorLayout: layout) }
            }, recovery: {
                try stage(trigger.rawValue) { try runPicker(appURL: appURL, layout: layout, trigger: trigger) }
            }, observe: WindowRecoveryInput.observe, log: { print($0) })
        } catch let failure as WindowInputAudit.Blocked {
            throw RunnerError.desktopBlocked("window-recovery input-or-pointer-unverified phase=\(failure.phase.rawValue)")
        }
    }

    static func withCleanup(_ name: String, _ body: () throws -> Void, cleanup: () -> Bool) throws {
        let result = Result { try body() }
        guard cleanup() else {
            if case .failure(let error) = result { print("RECOVERY_FAILURE original=\(error)") }
            throw RunnerError.desktopBlocked("CLEANUP_FAILED \(name)")
        }
        try result.get()
    }

    private static func runPicker(appURL: URL, layout: RecoveryLayout, trigger: RecoveryTrigger) throws {
        var saved: [String: Data] = [:]
        try RegionCaptureFixture.withCandidate(appURL: appURL, guardedSavePanel: true, strictCleanup: true, afterExit: { directory in
            guard saved.count == (trigger == .postConfirm ? 2 : 1) else {
                throw RunnerError.assertionFailed("recovery-output-count actual=\(saved.count)")
            }
            try RegionSavePNGE2E.checkDirectory(directory, previous: saved, newName: nil)
            print("STEP_PASS name=recovery-after-exit unchanged=\(saved.count)")
        }) { fixture in
            guard fixture.scale == 1, fixture.displaySize == layout.display.size,
                  NSScreen.screens.first?.visibleFrame == layout.visible else {
                throw RunnerError.desktopBlocked("window-recovery display-changed")
            }
            _ = try fixture.prepareGrid(round: 1)
            let pair = RecoveryWindows(layout: layout)
            try pair.withWindows(fixture) {
                try exercisePicker(fixture, pair: pair, trigger: trigger, saved: &saved)
            }
        }
    }

    private static func exercisePicker(_ fixture: RegionCaptureFixture, pair: RecoveryWindows, trigger: RecoveryTrigger,
                                       saved: inout [String: Data]) throws {
        _ = try fixture.enterRegion(round: 1)
        let picker = try RecoveryPicker(fixture, pair: pair, trigger: trigger)
        try picker.expectEmpty()

        try picker.withRestoredPointer {
            // A click here initially belongs to the front window. Only
            // removing that candidate can expose the back at the same point.
            try picker.approachFront()
            switch trigger {
            case .postConfirm: try picker.clickOnceThenClose()
            case .shiftVanished: try picker.selectBothCloseFrontThenRelease()
            }
            try picker.dismissFailure()
            // Prove automatic re-selection before any move can trigger it.
            try picker.verifyRestoredHover()
            // Leave the back as well, so a stale, static hover cannot pass.
            if trigger == .shiftVanished {
                try picker.move(to: pair.layout.point(408), above: fixture.recoveryGrid())
                try picker.expectEdges(.clear, .clear, step: "shift-leave-both", gridOnly: true)
            }
            try picker.move(to: pair.exposed, above: pair.back)
            try picker.expectEdges(.hovered, .dimmed, step: "after-alert-back-only")
            try picker.expectEmpty()
            try picker.move(to: pair.overlap, above: pair.back)
            try picker.expectEdges(.hovered, .dimmed, step: "back-at-former-front-point")
            try picker.updateBack()
            try picker.expectEmpty()
            try picker.confirmBack()
        }
        let name = "Recovery-\(UUID().uuidString).png"
        let first = try saveBack(fixture, name: name, palette: pair.palette, previous: [:])
        saved[name] = first
        guard trigger == .postConfirm else { return }

        // A fresh success-only session, in the same process.
        let originalPID = fixture.process.processIdentifier
        let next = "Next-\(UUID().uuidString).png"
        let colors = Array(pair.palette.reversed())
        try pair.prepareNextSession(fixture, pid: picker.binding.pid, displayID: picker.originalDisplay)
        _ = try fixture.enterRegion(round: 2)
        guard fixture.process.isRunning, fixture.process.processIdentifier == originalPID else {
            throw RunnerError.assertionFailed("next-session expected=same-child-fresh-picker")
        }
        let nextPicker = try RecoveryPicker(fixture, pair: pair)
        // Keep the first pattern visible until the second picker has frozen it.
        try nextPicker.updateBack(colors: colors)
        try nextPicker.confirmBack()
        let data = try saveBack(fixture, name: next, palette: colors, previous: saved)
        guard data != first else { throw RunnerError.assertionFailed("next-session stale-output") }
        saved[next] = data
        print("STEP_PASS name=next-session pid=\(originalPID) newGrid=true previousUnchanged=true")
    }

    private static func saveBack(_ fixture: RegionCaptureFixture, name: String,
                                 palette: [RegionCopyFixture.RGB], previous: [String: Data]) throws -> Data {
        let (panel, canvas) = try fixture.openWindowSavePanel()
        guard canvas == CGSize(width: 224, height: 144) else {
            throw RunnerError.assertionFailed("retry-canvas expected=224x144 actual=\(canvas)")
        }
        return try RegionSavePNGE2E.savePNG(fixture, panel: panel, name: name, previous: previous) {
            try RegionSavePNGE2E.verify($0, scale: 1, palette: palette)
        }
    }
}

struct RecoveryBinding {
    let id: CGWindowID
    let pid: pid_t
    let display: CGRect

    @MainActor
    func requireCurrent() throws {
        guard let records = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              records.count == 1, let record = records.first,
              record[kCGWindowNumber as String] as? CGWindowID == id,
              record[kCGWindowOwnerPID as String] as? pid_t == pid,
              record[kCGWindowLayer as String] as? Int == NSWindow.Level.screenSaver.rawValue,
              record[kCGWindowIsOnscreen as String] as? Bool == true,
              let bounds = record[kCGWindowBounds as String] as? NSDictionary,
              CGRect(dictionaryRepresentation: bounds) == display else {
            throw RunnerError.desktopBlocked("recovery-overlay expected=original-id-pid-level-frame")
        }
    }
}

@MainActor
final class RecoveryPicker {
    let fixture: RegionCaptureFixture
    let ax: StatusMenu
    let overlay: AXUIElement
    let pair: RecoveryWindows
    let binding: RecoveryBinding
    let trigger: RecoveryTrigger
    private var startPointer: CGPoint?
    private var lastMove: CGPoint?
    private(set) var inputStart: [UInt32]?
    private(set) var closeTime: UInt64?
    var pinnedSheet: SheetGeometry?
    let originalDisplay: CGDirectDisplayID

    init(_ fixture: RegionCaptureFixture, pair: RecoveryWindows, trigger: RecoveryTrigger = .postConfirm) throws {
        self.trigger = trigger
        self.fixture = fixture
        self.pair = pair
        ax = StatusMenu(process: fixture.process)
        guard let displayID = NSScreen.screens.first?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                as? CGDirectDisplayID else { throw RunnerError.desktopBlocked("recovery-display-unverified") }
        originalDisplay = displayID
        let windows = try fixture.captureWindows()
        guard windows.count == 1, let window = windows.first,
              let owner = try ax.onScreen(window), owner == pair.layout.display else {
            throw RunnerError.desktopBlocked("window-picker expected=one-numbered-overlay")
        }
        overlay = window
        let id = try fixture.bindRecovery(exposed: pair.exposed, overlap: pair.overlap)
        binding = RecoveryBinding(id: id, pid: fixture.process.processIdentifier, display: pair.layout.display)
        try checkBinding()
    }

    private func checkBinding() throws {
        try StatusItemMenuE2E.requireDesktop()
        let display = pair.layout.display
        guard fixture.process.isRunning, binding.pid == fixture.process.processIdentifier,
              NSScreen.screens.count == 1, NSScreen.screens.first?.frame == display,
              NSScreen.screens.first?.visibleFrame == pair.layout.visible,
              fixture.displaySize == display.size, fixture.scale == 1, CGPreflightPostEventAccess(),
              try pickerTree().sheet == nil, try focused(overlay), NSEvent.pressedMouseButtons == 0 else {
            throw RunnerError.desktopBlocked("recovery-overlay expected=focused-1x-picker")
        }
        var hits = ["not-read", "not-read"]
        for (i, point) in [pair.exposed, pair.overlap].enumerated() {
            let target = point == pair.overlap && !pair.frontClosed ? pair.front : pair.back
            try requireLocalHit(point)
            let number = try fixture.hoverOverlay(at: point, above: target) { [binding, pair] top, lower in
                hits[i] = "pickerTop=\(top == Int(binding.id)) \(pair.hitFlags(lower))"
            }
            guard number == Int(binding.id) else {
                throw RunnerError.desktopBlocked("recovery-overlay expected=both-hits-on-original-picker"
                    + " exposed={\(hits[0])} overlap={\(hits[1])}")
            }
        }
        try pair.checkPair(below: binding.id)
        try binding.requireCurrent()
    }

    func updateBack(colors: [RegionCopyFixture.RGB]? = nil) throws {
        try requireTarget()
        try pair.updateBack(below: binding.id, colors: colors)
        try requireTarget()
    }

    func expectEmpty() throws {
        if let bound = pinnedSheet {
            _ = try requireSheet(bound)
        } else {
            guard try pickerTree().sheet == nil else { throw RunnerError.desktopBlocked("unexpected-picker-sheet") }
        }
        try fixture.verifyOutputDirectory()
        try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: [:], newName: nil)
    }

    func focused(_ window: AXUIElement) throws -> Bool {
        guard let current = try ax.attribute(ax.application, kAXFocusedWindowAttribute, optional: true),
              CFEqual(current, window) else { return false }
        var pid: pid_t = 0
        return AXUIElementGetPid(window, &pid) == .success && pid == fixture.process.processIdentifier
    }

    private func requireLocalHit(_ point: CGPoint) throws {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(ax.application, Float(point.x), Float(point.y), &hit) == .success,
              let hit, try CFEqual(hit, overlay) || pickerTree().children.contains(where: { CFEqual($0, hit) }) else {
            throw RunnerError.desktopBlocked("recovery-picker app-hit-not-original-overlay")
        }
    }

    func withRestoredPointer(_ body: () throws -> Void) throws {
        guard let start = CGEvent(source: nil)?.location else {
            throw RunnerError.desktopBlocked("recovery-pointer expected=readable-location")
        }
        startPointer = start
        try WindowRecoveryE2E.withCleanup("recovery-pointer", body) {
            guard let lastMove else { return true }
            return WindowRecoveryInput.restore(from: lastMove, to: start)
        }
    }

    private func requireTarget() throws {
        try checkBinding()
        guard WindowRecoveryInput.idle(at: lastMove ?? startPointer) else {
            throw RunnerError.desktopBlocked("recovery-input expected=idle-focused-overlay")
        }
    }

    func requirePoint(_ point: CGPoint, above window: NSWindow) throws {
        try requireTarget()
        try requireLocalHit(point)
        guard window.level == .normal, try fixture.hoverOverlay(at: point, above: window) == Int(binding.id),
              WindowRecoveryInput.idle(at: lastMove ?? startPointer) else {
            throw RunnerError.desktopBlocked("recovery-input expected=picker-directly-over-target")
        }
    }

    // One traverse from the clear grid through the exposed front into the overlap.
    func approachFront() throws {
        let grid = try fixture.recoveryGrid()
        try move(to: pair.layout.point(440), above: grid)
        try move(to: pair.layout.point(408), above: grid)
        try expectEdges(.clear, .clear, step: "grid-outside-pair", gridOnly: true)
        try move(to: pair.layout.point(280), above: pair.front)
        try expectEdges(.dimmed, .hovered, step: "front-only-interior")
        try move(to: pair.overlap, above: pair.front)
        try expectEdges(.dimmed, .hovered, step: "initial-front")
    }

    func move(to point: CGPoint, above window: NSWindow) throws {
        guard let route = pair.layout.route(from: lastMove, to: point) else {
            throw RunnerError.desktopBlocked("recovery-path outside-verified-route")
        }
        if route.isEmpty { return try requirePoint(point, above: window) }
        for next in route {
            let local = CGPoint(x: next.x, y: pair.layout.display.height - next.y)
            let target: NSWindow
            if !pair.frontClosed && pair.front.frame.contains(local) { target = pair.front }
            else if pair.back.frame.contains(local) { target = pair.back }
            else { target = try fixture.recoveryGrid() }
            guard next != point || target === window else {
                throw RunnerError.desktopBlocked("recovery-path expected=known-endpoint")
            }
            try requirePoint(next, above: target)
            guard let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                     mouseCursorPosition: next, mouseButton: .left) else {
                throw RunnerError.desktopBlocked("recovery-move expected=pointer-event")
            }
            move.flags = []
            move.post(tap: .cghidEventTap)
            lastMove = next
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            try requirePoint(next, above: target)
            guard CGEvent(source: nil)?.location == next else {
                throw RunnerError.desktopBlocked("recovery-move expected=unchanged-pointer-at-target")
            }
        }
    }

    private func inputCounts() -> [UInt32] {
        let events: [CGEventType] = [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .mouseMoved,
                                     .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
                                     .flagsChanged, .keyDown, .keyUp, .scrollWheel]
        return [CGEventSourceStateID.hidSystemState, .combinedSessionState].flatMap { state in
            events.map { CGEventSource.counterForEventType(state, eventType: $0) }
        }
    }

    func beginDirectedSelection() throws -> [UInt32] {
        guard trigger == .shiftVanished, inputStart == nil, closeTime == nil, lastMove == pair.overlap else {
            throw RunnerError.desktopBlocked("shift-selection expected=fresh-picker-at-overlap")
        }
        let before = inputCounts()
        try requireIdleHelp("before-shift")
        inputStart = before
        return before
    }

    func closeSelectedFront() throws {
        guard trigger == .shiftVanished, let inputStart, closeTime == nil, pair.canCloseOriginalFront else {
            throw RunnerError.desktopBlocked("shift-close expected=live-original-front")
        }
        try verifyConfirmationInput(since: inputStart)
        pair.recordTimedClose()
        pair.front.close()
        closeTime = DispatchTime.now().uptimeNanoseconds
    }

    func verifyConfirmationInput(since before: [UInt32]) throws {
        let delta = zip(inputCounts(), before).map { Int64($0) - Int64($1) }
        guard trigger.acceptsInput(delta), CGEvent(source: nil)?.location == pair.overlap,
              NSEvent.pressedMouseButtons == 0 else {
            throw RunnerError.desktopBlocked("confirmation-input trigger=\(trigger.rawValue) actual=\(delta)")
        }
    }

    private var helpBaseline = WindowCaptureProgress.HelpBaseline()

    private struct HelpSample {
        let start: UInt64
        let end: UInt64
        let code: AXError
        let value: WindowCaptureProgress.Reading

        var detail: String { "\(start)...\(end)/\(code.rawValue)/\(value.rawValue)" }
    }

    // The caller has already bound this immutable AXWindow and candidate.
    // Do not search another window, dispatch AX actions or pump input here.
    private func readCaptureHelp(initial: Bool = false) -> HelpSample {
        var raw: CFTypeRef?
        let start = DispatchTime.now().uptimeNanoseconds
        let code = AXUIElementCopyAttributeValue(overlay, kAXHelpAttribute as CFString, &raw)
        let value: WindowCaptureProgress.Reading
        if code == .success, let text = raw as? String {
            value = helpBaseline.classify(text, initial: initial)
        } else if (code == .noValue || code == .attributeUnsupported) && raw == nil {
            // AppKit may omit the optional attribute when accessibilityHelp is nil.
            value = .absent
        } else {
            value = .unreadable
        }
        return HelpSample(start: start, end: DispatchTime.now().uptimeNanoseconds, code: code, value: value)
    }

    @discardableResult
    func requireIdleHelp(_ phase: String) throws -> WindowCaptureProgress.Reading {
        var pid: pid_t = 0
        guard fixture.process.isRunning, fixture.process.processIdentifier == binding.pid,
              AXUIElementGetPid(overlay, &pid) == .success, pid == binding.pid,
              AXUIElementSetMessagingTimeout(overlay, 0.25) == .success else {
            throw RunnerError.desktopBlocked("capture-help phase=\(phase) original-picker-unverified")
        }
        let sample = readCaptureHelp(initial: inputStart == nil)
        print("CAPTURE_HELP phase=\(phase) sample=\(sample.detail)")
        guard helpBaseline.matches(sample.value),
              sample.value != .original || helpBaseline.matches(readCaptureHelp().value) else {
            throw RunnerError.desktopBlocked("capture-help phase=\(phase) expected=idle actual=\(sample.value.rawValue)")
        }
        return sample.value
    }

    private func closeWhenConfirmed(_ baseline: WindowCaptureProgress.Reading, before: [UInt32],
                                    down: UInt64, up: UInt64, sent: UInt64) throws {
        guard var gate = WindowCaptureProgress(baseline: baseline, down: down, up: up, sent: sent) else {
            throw RunnerError.desktopBlocked("capture-help invalid-baseline-or-event-order")
        }
        var samples = [HelpSample]()
        samples.reserveCapacity(128)
        var closing: UInt64?
        defer {
            // Delay formatting and output until the close has been sent or refused.
            let changes = samples.indices.filter { i in
                i < 3 || i == samples.count - 1 || samples[i].code != samples[i - 1].code
                    || samples[i].value != samples[i - 1].value
            }
            let trace = changes.map { "\($0 + 1)=\(samples[$0].detail)" }.joined(separator: ",")
            print("POSTCONFIRM_TIMING downNs=\(down) upNs=\(up) sentNs=\(sent) reads=\(samples.count)"
                  + " firstChangesLast=[\(trace)] closingNs=\(closing.map(String.init) ?? "not-sent")"
                  + " closedNs=\(closeTime.map(String.init) ?? "not-sent")")
        }
        while true {
            let elapsed = DispatchTime.now().uptimeNanoseconds - sent
            guard elapsed < WindowCaptureProgress.limit else { break }
            let remaining = Float(WindowCaptureProgress.limit - elapsed) / 1_000_000_000
            guard remaining >= 0.001, AXUIElementSetMessagingTimeout(overlay, remaining) == .success else {
                throw RunnerError.desktopBlocked("capture-help deadline-or-AX-timeout-configuration")
            }
            let sample = readCaptureHelp()
            samples.append(sample)
            switch gate.observe(sample.value, start: sample.start, end: sample.end) {
            case .observe:
                continue
            case .stop:
                throw RunnerError.desktopBlocked("capture-help refused-or-expired code=\(sample.code.rawValue) state=\(sample.value.rawValue)")
            case .close:
                // No further AX calls between the positive reply and close.
                try verifyConfirmationInput(since: before)
                guard fixture.process.isRunning, fixture.process.processIdentifier == binding.pid,
                      pair.canCloseOriginalFront else { throw RunnerError.desktopBlocked("capture-help target-lost") }
                let now = DispatchTime.now().uptimeNanoseconds
                guard now >= sample.end, now - sent < WindowCaptureProgress.limit else { break }
                closing = now
                pair.recordTimedClose()
                pair.front.close()
                closeTime = DispatchTime.now().uptimeNanoseconds
                return
            }
            break
        }
        throw RunnerError.desktopBlocked("capture-help confirmation-deadline")
    }

    // This first click cannot use the normal post-click wait. Validate the
    // original AX/CG target BEFORE down, and post exactly one balanced pair.
    func clickOnceThenClose() throws {
        let point = pair.overlap
        guard trigger == .postConfirm, !pair.frontClosed, inputStart == nil, closeTime == nil,
              let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else {
            throw RunnerError.desktopBlocked("postconfirm-input expected=one-titled-window-and-event-pair")
        }
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        let before = inputCounts()
        try expectEmpty()
        try requirePoint(point, above: pair.front)
        let baseline = try requireIdleHelp("before-click")
        guard try fixture.hoverOverlay(at: point, above: pair.front) == Int(binding.id),
              down.flags.isEmpty, up.flags.isEmpty, CGEvent(source: nil)?.location == point,
              fixture.process.isRunning, NSEvent.pressedMouseButtons == 0, inputCounts() == before else {
            throw RunnerError.desktopBlocked("postconfirm-input expected=stable-picker")
        }
        inputStart = before
        let downTime = DispatchTime.now().uptimeNanoseconds
        down.timestamp = downTime
        down.post(tap: .cghidEventTap)
        usleep(25_000)
        let upTime = DispatchTime.now().uptimeNanoseconds
        up.timestamp = upTime
        up.post(tap: .cghidEventTap)
        let sent = DispatchTime.now().uptimeNanoseconds
        try closeWhenConfirmed(baseline, before: before, down: downTime, up: upTime, sent: sent)
        try waitForClosedFront(.afterUp, before: before)
        try verifyConfirmationInput(since: before)
        try binding.requireCurrent()
        print("STEP_PASS name=mouse-up-then-close awaiting=Window-Capture-Unavailable")
    }

    enum ClosePhase: String { case afterUp = "after-up", atSheet = "at-sheet" }

    func waitForClosedFront(_ phase: ClosePhase, before: [UInt32]) throws {
        try pair.verifyTimedClose(phase: phase, ax: ax) {
            switch phase {
            case .afterUp:
                // initialSheet owns the first post-close candidate AX read.
                try requirePendingSheetSafety(before)
                return "bound=true attachedSheet=not-read"
            case .atSheet:
                guard let pinnedSheet else { throw RunnerError.desktopBlocked("sheet-not-bound") }
                try verifyConfirmationInput(since: before)
                guard fixture.process.isRunning, fixture.process.processIdentifier == binding.pid else {
                    throw RunnerError.desktopBlocked("postconfirm-close original-candidate-lost")
                }
                try binding.requireCurrent()
                // A read failure here must not fall into StatusMenu.wait's retry path.
                do { try requireSheet(pinnedSheet) }
                catch { throw RunnerError.desktopBlocked("postconfirm-sheet stage=\(phase.rawValue) reason=\(error)") }
                try verifyConfirmationInput(since: before)
                return "bound=true attachedSheet=true"
            }
        }
    }

    func verifyRestoredHover() throws {
        guard let before = inputStart, lastMove == pair.overlap, pinnedSheet == nil else {
            throw RunnerError.desktopBlocked("sheet-recovery missing-original-click")
        }
        try verifyConfirmationInput(since: before)
        try requirePoint(pair.overlap, above: pair.back)
        try requireIdleHelp("restored-picker")
        try expectEmpty()
        try expectEdges(.hovered, .dimmed, step: "restored-back-before-any-move")
        try requirePoint(pair.overlap, above: pair.back)
        try verifyConfirmationInput(since: before)
    }

    func confirmBack() throws {
        try fixture.clickWindow(at: pair.overlap, verifyPointer: true) { number in
            guard number == Int(binding.id), pair.frontClosed else {
                throw RunnerError.desktopBlocked("retry-click expected=original-picker-after-closure")
            }
            try requirePoint(pair.overlap, above: pair.back)
        }
    }

    func expectEdges(_ back: RecoveryEdge, _ front: RecoveryEdge, step: String, gridOnly: Bool = false) throws {
        let expected = [back, front]
        var stable = 0
        try ax.wait(step, expected: "\(expected.map(\.rawValue))") { actual -> Void? in
            let observed: [RecoveryEdge]
            do {
                observed = try RecoveryEdge.read(sample(), requireMarker: !pair.frontClosed && !gridOnly, gridOnly: gridOnly)
            } catch let error as RecoveryEdge.InvalidStrip {
                throw RunnerError.desktopBlocked("recovery-strip step=\(step) reason=\(error)")
            }
            stable = observed == expected ? stable + 1 : 0
            actual = "\(observed.map(\.rawValue)) window=\(binding.id) stable=\(stable)"
            return stable == 2 ? () : nil
        }
    }

    private func sample() throws -> CGImage {
        let strip = pair.layout.strip
        let frozen = pair.layout.back.union(pair.layout.front)
        let local = CGRect(x: strip.minX, y: pair.layout.display.height - strip.maxY,
                           width: strip.width, height: strip.height)
        guard strip == strip.integral, strip.size == CGSize(width: 368, height: 16),
              frozen.contains(local), CGPreflightScreenCaptureAccess() else {
            throw RunnerError.desktopBlocked("recovery-edges expected=bounded-fixture-strip")
        }
        try requireTarget()
        let image = try WindowOverlayStrip.capture(strip, fixture: fixture, overlay: overlay,
                                                   id: binding.id, above: pair.back, display: binding.display)
        try requireTarget()
        return image
    }
}
