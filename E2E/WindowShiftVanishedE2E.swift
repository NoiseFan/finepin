import AppKit
import ApplicationServices

extension RecoveryPicker {
    // The physical pointer stays over the overlap until after dismissal. Only
    // the original picker process receives the Shift gesture. Confirming on
    // an error path would be unsafe: abandon the private source and let the
    // fixture terminate its candidate. Never synthesize a system key release.
    func selectBothCloseFrontThenRelease() throws {
        let before = try beginDirectedSelection()
        let gesture = try DirectedShift()
        func check(_ point: CGPoint, above target: NSWindow) throws {
            try expectEmpty()
            try requirePoint(point, above: target)
            try verifyConfirmationInput(since: before)
        }

        try check(pair.overlap, above: pair.front)
        gesture.flags(held: true, pid: binding.pid)
        try check(pair.exposed, above: pair.back)
        try gesture.move(to: pair.exposed, pid: binding.pid)
        try expectEdges(.hovered, .dimmed, step: "shift-back-candidate")
        try check(pair.exposed, above: pair.back)
        try gesture.click(at: pair.exposed, pid: binding.pid)
        try expectEdges(.selected, .dimmed, step: "shift-back-selected")

        try check(pair.overlap, above: pair.front)
        try gesture.move(to: pair.overlap, pid: binding.pid)
        try expectEdges(.selected, .hovered, step: "shift-front-candidate")
        try check(pair.overlap, above: pair.front)
        try gesture.click(at: pair.overlap, pid: binding.pid)
        try expectEdges(.selected, .selected, step: "shift-both-selected")

        try check(pair.overlap, above: pair.front)
        try closeSelectedFront()
        try pair.verifyTimedClose(phase: .afterUp, ax: ax) {
            try verifyConfirmationInput(since: before)
            try binding.requireCurrent()
            try expectEmpty()
            return "shiftRelease=pending"
        }
        // The picker has a frozen image. Both outlines must persist even
        // though AppKit and WindowServer now agree the front window is gone.
        try expectEdges(.selected, .selected, step: "shift-both-before-release")
        try requireIdleHelp("shift-before-release")
        try check(pair.overlap, above: pair.back)
        gesture.flags(held: false, pid: binding.pid)
        print("STEP_START name=shift-release target=pid-\(binding.pid) closedNs=\(closeTime ?? 0)"
              + " sentNs=\(DispatchTime.now().uptimeNanoseconds)")
    }
}

private struct DirectedShift {
    private let source: CGEventSource
    private let press: CGEvent
    private let release: CGEvent

    init() throws {
        guard let source = CGEventSource(stateID: .privateState),
              let press = CGEvent(source: source), let release = CGEvent(source: source) else {
            throw RunnerError.desktopBlocked("shift-selection private-events-unavailable")
        }
        // AppKit sees flagsChanged. No keyDown or keyUp enters an event tap.
        for event in [press, release] {
            event.type = .flagsChanged
            event.setIntegerValueField(.keyboardEventKeycode, value: 56)
        }
        press.flags = .maskShift
        release.flags = []
        self.source = source
        self.press = press
        self.release = release
    }

    func flags(held: Bool, pid: pid_t) {
        let event = held ? press : release
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        event.postToPid(pid)
    }

    private func mouse(_ type: CGEventType, at point: CGPoint) throws -> CGEvent {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: point, mouseButton: .left) else {
            throw RunnerError.desktopBlocked("shift-selection missing-mouse-event")
        }
        event.flags = .maskShift
        return event
    }

    func move(to point: CGPoint, pid: pid_t) throws {
        try mouse(.mouseMoved, at: point).postToPid(pid)
    }

    func click(at point: CGPoint, pid: pid_t) throws {
        let down = try mouse(.leftMouseDown, at: point)
        let up = try mouse(.leftMouseUp, at: point)
        for event in [down, up] {
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.postToPid(pid)
        }
    }
}
