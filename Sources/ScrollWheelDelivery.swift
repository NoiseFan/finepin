import AppKit
import ApplicationServices

extension ScrollWheel {
    convenience init?(source: PinSource) {
        let bounds = CGDisplayBounds(source.displayID)
        self.init(source: source, displayBounds: bounds, resolve: { point in
            guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(),
                  PinScreenCapture.signature(for: source.displayID) == source.signature,
                  CGDisplayBounds(source.displayID) == bounds,
                  let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                           kCGNullWindowID) as? [[String: Any]] else { return nil }
            return ScrollWheelTarget.front(at: point, windows: windows,
                                           excluding: ProcessInfo.processInfo.processIdentifier) { pid, layer, frame in
                // The Dock can publish a display-sized tracking surface.
                // Only its non-reserved interior permits input through it.
                guard layer == CGWindowLevelForKey(.dockWindow), frame.contains(bounds),
                      NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.dock",
                      let screen = NSScreen.screens.first(where: {
                          $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
                              == source.displayID
                      }) else { return false }
                let visible = screen.visibleFrame
                let appKitPoint = CGPoint(x: screen.frame.minX + (point.x - bounds.minX) * screen.frame.width / bounds.width,
                                          y: screen.frame.maxY - (point.y - bounds.minY) * screen.frame.height / bounds.height)
                return visible.contains(appKitPoint)
            }
        }, post: Self.post, read: { target, point in
            await Task.detached { ScrollWheelAX.position(of: target, at: point) }.value
        })
    }

    func forwardManual(_ event: NSEvent) -> Result {
        guard let input = Self.manualInput(event) else { return .ignored }
        return forwardManual(at: input.point, delta: input.delta)
    }

    static func manualInput(_ event: NSEvent) -> (point: CGPoint, delta: ScrollWheelDelta)? {
        guard event.type == .scrollWheel, let wheel = event.cgEvent,
              let delta = ScrollWheelDelta(
                  continuous: wheel.getIntegerValueField(.scrollWheelEventIsContinuous) != 0,
                  pixels: wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis1),
                  lines: wheel.getIntegerValueField(.scrollWheelEventDeltaAxis1),
                  fixed: wheel.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1),
                  phase: wheel.getIntegerValueField(.scrollWheelEventScrollPhase),
                  momentum: wheel.getIntegerValueField(.scrollWheelEventMomentumPhase)
              ) else { return nil }
        return (wheel.location, delta)
    }

    private static func post(_ target: ScrollWheelTarget, at point: CGPoint, delta: ScrollWheelDelta) -> Bool {
        let amount = delta.continuous ? delta.pixels : delta.lines ?? 0
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: delta.continuous ? .pixel : .line,
                                  wheelCount: 1, wheel1: amount, wheel2: 0, wheel3: 0) else { return false }
        event.location = point
        event.flags = []
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(target.windowID))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(target.windowID))
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: delta.continuous ? 1 : 0)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: delta.phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: delta.momentum)
        if let lines = delta.lines, let fixed = delta.fixed {
            event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(lines))
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: fixed)
        }
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(delta.pixels))
        event.postToPid(target.pid)
        return true
    }
}

private enum ScrollWheelAX {
    private enum Failure: Error { case unavailable }

    static func position(of target: ScrollWheelTarget, at point: CGPoint) -> ScrollWheelPosition? {
        let application = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(application, 0.1)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(application, Float(point.x), Float(point.y), &hit) == .success,
              let hit else { return nil }

        func attribute(_ node: AXUIElement, _ key: CFString) throws -> CFTypeRef? {
            var pid: pid_t = 0
            guard AXUIElementGetPid(node, &pid) == .success, pid == target.pid else { throw Failure.unavailable }
            AXUIElementSetMessagingTimeout(node, 0.1)
            var value: CFTypeRef?
            switch AXUIElementCopyAttributeValue(node, key, &value) {
            case .success: return value
            case .noValue, .attributeUnsupported: return nil
            default: throw Failure.unavailable
            }
        }

        func element(_ node: AXUIElement, _ key: CFString) throws -> AXUIElement? {
            guard let value = try attribute(node, key) else { return nil }
            guard CFGetTypeID(value) == AXUIElementGetTypeID() else { throw Failure.unavailable }
            return (value as! AXUIElement)
        }

        func number(_ node: AXUIElement, _ key: CFString) -> Double? {
            guard let value = try? attribute(node, key), CFGetTypeID(value) == CFNumberGetTypeID() else { return nil }
            return (value as? NSNumber)?.doubleValue
        }

        return try? ScrollWheelPosition.read(
            from: hit,
            parent: { try? element($0, kAXParentAttribute as CFString) },
            bar: { try element($0, kAXVerticalScrollBarAttribute as CFString) },
            value: { number($0, kAXValueAttribute as CFString) },
            maximum: { number($0, kAXMaxValueAttribute as CFString) }
        )
    }
}
