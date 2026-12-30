import AppKit
import ApplicationServices

@MainActor
enum RegionToolbarCopyE2E {
    static func run(appURL: URL) throws {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
            throw RunnerError.desktopBlocked("runner needs Accessibility and permission to post input")
        }
        guard let screen = NSScreen.screens.first,
              screen.visibleFrame.width >= 500, screen.visibleFrame.height >= 400 else {
            throw RunnerError.desktopBlocked("an unlocked desktop with a usable primary display is required")
        }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "dev.finepin.app").isEmpty else {
            throw RunnerError.desktopBlocked("quit the existing Finepin instance before running this case")
        }
        let application = NSApplication.shared
        application.setActivationPolicy(.regular)
        application.finishLaunching()
        let session = try CopyDesktopSession(appURL: appURL, screen: screen)
        defer { session.close() }
        print("CANDIDATE path=\(appURL.path) pid=\(session.pid) scale=\(screen.backingScaleFactor) displays=\(NSScreen.screens.count) os=\(ProcessInfo.processInfo.operatingSystemVersionString)")
        try session.showFixture()

        for round in 1...2 {
            print("STEP_START round=\(round) name=prepare-color-fixture")
            let expected = session.fixture.prepare(round: round)
            let clipboardBeforeClick = try session.clipboard.seed()
            let baselineWindows = session.visibleFinepinWindows()
            try require(baselineWindows.isEmpty, "round \(round): unexpected Finepin window before menu entry")

            print("STEP_START round=\(round) name=open-region-from-menu")
            try session.openRegionFromMenu()
            let overlayIDs = try session.waitForRegionOverlay()
            try require(session.copyButton() == nil, "round \(round): Copy appeared before selection")
            print("STEP_PASS round=\(round) name=overlay-open windows=\(overlayIDs.sorted())")

            print("STEP_START round=\(round) name=drag-and-click-visible-copy")
            let region = session.fixture.selectionOnDesktop
            try session.dragSelection(region)
            let button = try session.waitForCopyButton(in: overlayIDs)
            try require(session.clipboard.changeCount == clipboardBeforeClick,
                        "round \(round): clipboard changed before clicking Copy")
            print("STEP_PASS round=\(round) name=copy-visible frame=\(button)")
            try session.click(at: CGPoint(x: button.midX, y: button.midY))

            print("STEP_START round=\(round) name=close-and-paste-in-receiver")
            try require(waitFor { session.visibleFinepinWindows().isEmpty },
                        "round \(round): Finepin windows did not close after click")
            let changeCount = session.clipboard.changeCount
            try require(changeCount > clipboardBeforeClick, "round \(round): Copy did not publish new clipboard data")
            session.clipboard.trackCopiedPNG()
            try require(waitFor { NSApp.isActive && session.fixture.window.isKeyWindow },
                        "round \(round): focus did not return to the fixture's paste receiver")
            try session.paste()
            guard waitFor({ session.fixture.receiver.pastedPNG != nil }),
                  let png = session.fixture.receiver.pastedPNG else {
                throw RunnerError.assertionFailed("round \(round): Cmd+V did not deliver PNG to the receiver")
            }
            let evidence = try session.writeEvidence(png, round: round)
            try session.fixture.verify(png, expected: expected, round: round)
            print("STEP_PASS round=\(round) name=paste-matches-selection changeCount=\(changeCount) png=\(evidence.path)")
        }
        try session.clipboard.restore()
    }

    fileprivate static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw RunnerError.assertionFailed(message) }
    }

    fileprivate static func waitFor(seconds: Double = 4, _ predicate: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            if predicate() { return true }
            pause(0.05)
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    fileprivate static func pause(_ interval: TimeInterval) {
        let until = Date().addingTimeInterval(interval)
        while let event = NSApp.nextEvent(matching: .any, until: until, inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
        NSApp.updateWindows()
    }
}

@MainActor
private final class CopyDesktopSession {
    let fixture: RegionCopyFixture
    let clipboard = ClipboardFixture()
    let pid: pid_t
    private let runningApp: NSRunningApplication
    private let app: AXUIElement
    private let originalFrontmost = NSWorkspace.shared.frontmostApplication
    private let originalPointer = CGEvent(source: nil)?.location
    private let cursorDisplayHeight: CGFloat

    init(appURL: URL, screen: NSScreen) throws {
        fixture = RegionCopyFixture(screen: screen)
        cursorDisplayHeight = screen.frame.maxY
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        // Override only this launch via NSArgumentDomain. An editor preference
        // must not route the copy fixture into the native region picker.
        open.arguments = ["-g", "-n", "-a", appURL.path, "--args", "-capture.destination", "quickActions"]
        try open.run()
        open.waitUntilExit()
        guard open.terminationStatus == 0 else {
            throw RunnerError.launchFailed("Launch Services could not open \(appURL.path)")
        }
        var launched: NSRunningApplication?
        _ = RegionToolbarCopyE2E.waitFor {
            launched = NSRunningApplication.runningApplications(withBundleIdentifier: "dev.finepin.app").first {
                $0.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == appURL
            }
            return launched != nil
        }
        guard let launched else {
            throw RunnerError.launchFailed("Finepin launched without the expected bundle identity at \(appURL.path)")
        }
        runningApp = launched
        pid = launched.processIdentifier
        app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
    }

    func close() {
        if !runningApp.isTerminated {
            runningApp.terminate()
            if !RegionToolbarCopyE2E.waitFor(seconds: 2, { self.runningApp.isTerminated }) {
                kill(pid, SIGKILL)
            }
        }
        do {
            try clipboard.restore()
        } catch {
            fputs("CLEANUP_FAILED \(error)\n", stderr)
        }
        fixture.window.close()
        if let originalPointer { CGWarpMouseCursorPosition(originalPointer) }
        originalFrontmost?.activate()
    }

    func showFixture() throws {
        fixture.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        try RegionToolbarCopyE2E.require(RegionToolbarCopyE2E.waitFor {
            NSApp.isActive && self.fixture.window.isKeyWindow
        }, "fixture could not receive keyboard focus")
    }

    func visibleFinepinWindows() -> Set<CGWindowID> {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(windows.compactMap { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid else { return nil }
            return window[kCGWindowNumber as String] as? CGWindowID
        })
    }

    func openRegionFromMenu() throws {
        var statusItem: AXUIElement?
        try RegionToolbarCopyE2E.require(RegionToolbarCopyE2E.waitFor {
            if let bar = self.attribute(self.app, kAXExtrasMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() {
                statusItem = self.children(bar as! AXUIElement).first
            }
            return statusItem != nil
        }, "Finepin menu-bar status item did not appear")
        guard let statusItem else { return }
        let menuPress = AXUIElementPerformAction(statusItem, kAXPressAction as CFString)
        // AppKit tracks the open menu before returning from AXPress.
        try RegionToolbarCopyE2E.require(menuPress == .success || menuPress == .cannotComplete,
                                         "could not open Finepin status item: AX error \(menuPress.rawValue)")
        var capture: AXUIElement?
        try RegionToolbarCopyE2E.require(RegionToolbarCopyE2E.waitFor {
            capture = self.find(in: statusItem, depth: 3) { node in
                let title = self.attribute(node, kAXTitleAttribute) as? String
                return title == "Capture Region" || title == "区域截图"
            }
            return capture != nil
        }, "Capture Region menu item was missing")
        if let capture { try press(capture, name: "Capture Region") }
    }

    func waitForRegionOverlay() throws -> Set<CGWindowID> {
        var ids: Set<CGWindowID> = []
        let frame = fixture.selectionOnDesktop
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let overlayOpened = RegionToolbarCopyE2E.waitFor(seconds: 8) {
            ids = self.visibleFinepinWindows()
            return ids.contains(self.frontWindow(at: center))
        }
        try RegionToolbarCopyE2E.require(overlayOpened,
                                         "region overlay did not cover fixture at \(center); windows=\(ids.sorted()) front=\(frontWindow(at: center))")
        return ids
    }

    func copyButton() -> AXUIElement? {
        let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        for window in windows {
            if let button = find(in: window, depth: 6, matching: { node in
                self.attribute(node, kAXIdentifierAttribute) as? String == "output.copy"
                    && self.attribute(node, kAXRoleAttribute) as? String == kAXButtonRole
            }) { return button }
        }
        return nil
    }

    func waitForCopyButton(in overlayIDs: Set<CGWindowID>) throws -> CGRect {
        var frame = CGRect.zero
        try RegionToolbarCopyE2E.require(RegionToolbarCopyE2E.waitFor {
            guard let button = self.copyButton(),
                  self.attribute(button, kAXEnabledAttribute) as? Bool == true,
                  let position: CGPoint = self.axValue(button, kAXPositionAttribute, type: .cgPoint, initial: .zero),
                  let size: CGSize = self.axValue(button, kAXSizeAttribute, type: .cgSize, initial: .zero) else { return false }
            let label = self.attribute(button, kAXTitleAttribute) as? String
            let description = self.attribute(button, kAXDescriptionAttribute) as? String
            guard [label, description].contains("Copy") || [label, description].contains("复制") else { return false }
            frame = CGRect(origin: position, size: size)
            return !frame.isEmpty && overlayIDs.contains(self.frontWindow(at: CGPoint(x: frame.midX, y: frame.midY)))
        }, "visible enabled Copy button was missing after release")
        return frame
    }

    func dragSelection(_ rect: CGRect) throws {
        let start = CGPoint(x: rect.minX, y: rect.minY)
        try postMouse(.mouseMoved, at: start)
        try postMouse(.leftMouseDown, at: start)
        for step in 1...4 {
            let point = CGPoint(x: start.x + rect.width * CGFloat(step) / 4,
                                y: start.y + rect.height * CGFloat(step) / 4)
            try postMouse(.leftMouseDragged, at: point)
        }
        let shownDuringDrag = copyButton() != nil
        try postMouse(.leftMouseUp, at: CGPoint(x: rect.maxX, y: rect.maxY))
        try RegionToolbarCopyE2E.require(!shownDuringDrag, "Copy appeared before mouse release")
    }

    func click(at point: CGPoint) throws {
        try postMouse(.mouseMoved, at: point)
        try postMouse(.leftMouseDown, at: point)
        try postMouse(.leftMouseUp, at: point)
    }

    func paste() throws {
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: keyDown) else {
                throw RunnerError.assertionFailed("could not create Cmd+V event")
            }
            event.flags = .maskCommand
            event.post(tap: .cghidEventTap)
            RegionToolbarCopyE2E.pause(0.05)
        }
    }

    func writeEvidence(_ png: Data, round: Int) throws -> URL {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FINEPIN_E2E_ARTIFACTS"]
                            ?? FileManager.default.temporaryDirectory
                                .appendingPathComponent("finepin-toolbar-copy-\(pid)").path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("toolbar-copy-round-\(round).png")
        try png.write(to: url, options: .atomic)
        return url
    }

    private func frontWindow(at quartzPoint: CGPoint) -> CGWindowID {
        let appKitPoint = CGPoint(x: quartzPoint.x, y: cursorDisplayHeight - quartzPoint.y)
        return CGWindowID(clamping: NSWindow.windowNumber(at: appKitPoint, belowWindowWithWindowNumber: 0))
    }

    private func postMouse(_ kind: CGEventType, at point: CGPoint) throws {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: point,
                                  mouseButton: .left) else {
            throw RunnerError.assertionFailed("could not create mouse event \(kind.rawValue)")
        }
        event.flags = []
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.post(tap: .cghidEventTap)
        RegionToolbarCopyE2E.pause(0.08)
    }

    private func press(_ element: AXUIElement, name: String) throws {
        let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        try RegionToolbarCopyE2E.require(result == .success, "could not press \(name): AX error \(result.rawValue)")
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }

    private func axValue<T>(_ element: AXUIElement, _ name: String, type: AXValueType, initial: T) -> T? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var result = initial
        let read = withUnsafeMutablePointer(to: &result) {
            AXValueGetValue(value as! AXValue, type, UnsafeMutableRawPointer($0))
        }
        return read ? result : nil
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private func find(in element: AXUIElement, depth: Int,
                      matching predicate: (AXUIElement) -> Bool) -> AXUIElement? {
        if predicate(element) { return element }
        guard depth > 0 else { return nil }
        for child in children(element) {
            if let match = find(in: child, depth: depth - 1, matching: predicate) { return match }
        }
        return nil
    }
}
