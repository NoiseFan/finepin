import AppKit

@MainActor
enum WindowRecoveryInput {
    static func observe(_ phase: WindowInputAudit.Phase) -> WindowInputAudit.Observation {
        func sample() -> WindowInputAudit.Sample {
            let hid = read(.hidSystemState)
            return .init(hid: hid, combined: read(.combinedSessionState))
        }
        let first = sample()
        Thread.sleep(forTimeInterval: 0.125)
        let second = sample()
        let observation = WindowInputAudit.Observation(first: first, second: second)
        let stable = observation.valid(original: first.hid.pointer)
        print("INPUT_AUDIT phase=\(phase.rawValue) ns=\(first.hid.start)...\(second.combined.end)"
              + " stable=\(stable) first=[\(first.detail)] second=[\(second.detail)]")
        return observation
    }

    static func idle(at point: CGPoint?) -> Bool {
        let hid = read(.hidSystemState)
        let session = read(.combinedSessionState)
        return WindowInputAudit.Sample(hid: hid, combined: session).idle(at: point)
    }

    static func restore(from last: CGPoint, to original: CGPoint) -> Bool {
        guard idle(at: last) else { return false }
        if last == original { return true }
        return CGWarpMouseCursorPosition(original) == .success && CGEvent(source: nil)?.location == original
    }

    private static func read(_ state: CGEventSourceStateID) -> WindowInputAudit.Reading {
        func activity() -> [UInt32] {
            let types: [CGEventType] = [
                .flagsChanged, .keyDown, .keyUp, .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp,
                .otherMouseDragged, .scrollWheel, .tabletPointer, .tabletProximity
            ]
            return types.map { CGEventSource.counterForEventType(state, eventType: $0) }
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let initial = activity()
        let pointer = CGEvent(source: nil)?.location
        let flags = CGEventSource.flagsState(state).rawValue
        let left = CGEventSource.keyState(state, key: 56)
        let right = CGEventSource.keyState(state, key: 60)
        let other = (0...127).contains { code in
            code != 56 && code != 60 && CGEventSource.keyState(state, key: CGKeyCode(code))
        }
        var buttons = UInt64(NSEvent.pressedMouseButtons)
        for button in [CGMouseButton.left, .right, .center] where CGEventSource.buttonState(state, button: button) {
            buttons |= 1 << button.rawValue
        }
        let same = CGEvent(source: nil)?.location == pointer
        let final = activity()
        return .init(start: start, end: DispatchTime.now().uptimeNanoseconds, flags: flags, leftShift: left,
                     rightShift: right, otherKeyDown: other, buttons: buttons, activity: final,
                     pointer: pointer, coherent: same && initial == final)
    }
}
