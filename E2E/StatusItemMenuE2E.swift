import AppKit
import ApplicationServices
import Security

@MainActor
enum StatusItemMenuE2E {
    enum Action { case inspect, quit }

    static func run(_ action: Action, appURL: URL) throws {
        try verifySignature(appURL)
        for (language, expectedQuit) in [("en", "Quit Finepin"), ("zh-Hans", "退出 Finepin")] {
            try requireDesktop()
            let process = Process()
            process.executableURL = appURL.appendingPathComponent("Contents/MacOS/Finepin")
            // NSArgumentDomain applies to this child only.
            process.arguments = ["-AppleLanguages", "(\(language))"]
            try process.run()
            let pid = process.processIdentifier
            print("CANDIDATE language=\(language) path=\(appURL.path) pid=\(pid)")
            do {
                let menu = StatusMenu(process: process)
                try menu.waitForCandidate(appURL)
                let item = try menu.statusItem(expected: "Finepin")
                try menu.open(item)
                let quit = try menu.visibleQuit(in: item, title: expectedQuit)
                if action == .quit {
                    try menu.pressQuitAndExpectExit(quit)
                }
            } catch {
                if !cleanUp(process) { fputs("CLEANUP_FAILED pid=\(pid) expected=exited actual=running\n", stderr) }
                throw error
            }
            guard cleanUp(process) else {
                throw RunnerError.assertionFailed("CLEANUP_FAILED pid=\(pid) expected=exited actual=running")
            }
        }
    }

    private static func verifySignature(_ url: URL) throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let expression = #"identifier "dev.finepin.app" and certificate leaf[subject.CN] = "Finepin Signing""#
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess,
              let requirement else {
            throw RunnerError.invalidApp("signature expected=Finepin Signing actual=unreadable path=\(url.path)")
        }
        let result = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement)
        guard result == errSecSuccess else {
            throw RunnerError.invalidApp("signature expected=Finepin Signing actual=OSStatus(\(result)) path=\(url.path)")
        }
    }

    fileprivate static func requireDesktop() throws {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        guard session?[kCGSessionOnConsoleKey] as? Bool == true,
              session?[kCGSessionLoginDoneKey] as? Bool == true,
              session?["CGSSessionScreenIsLocked"] as? Bool != true, !NSScreen.screens.isEmpty else {
            throw RunnerError.desktopBlocked("expected=unlocked-console-with-display actual=desktop-unavailable")
        }
        guard AXIsProcessTrusted() else {
            throw RunnerError.desktopBlocked("expected=runner-Accessibility actual=denied")
        }
    }

    private static func cleanUp(_ process: Process) -> Bool {
        let pid = process.processIdentifier
        for signal in [SIGTERM, SIGKILL] where process.isRunning {
            print("CLEANUP_SIGNAL pid=\(pid) signal=\(signal)")
            kill(pid, signal)
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.025)
            }
        }
        guard !process.isRunning else { return false }
        print("CLEANUP_PASS pid=\(pid) status=\(process.terminationStatus)")
        return true
    }
}

@MainActor
private struct StatusMenu {
    let process: Process
    let application: AXUIElement

    init(process: Process) {
        self.process = process
        application = AXUIElementCreateApplication(process.processIdentifier)
    }

    func waitForCandidate(_ url: URL) throws {
        try wait("candidate-identity", expected: url.path) { actual -> Void? in
            guard let app = NSRunningApplication(processIdentifier: process.processIdentifier) else { return nil }
            actual = "\(app.bundleIdentifier ?? "-") \(app.bundleURL?.path ?? "-")"
            guard app.bundleIdentifier == "dev.finepin.app",
                  app.bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == url,
                  app.executableURL?.standardizedFileURL.resolvingSymlinksInPath() == process.executableURL,
                  app.isFinishedLaunching else { return nil }
            return ()
        }
    }

    func statusItem(expected: String) throws -> AXUIElement {
        try wait("status-item", expected: "visible enabled AXMenuBarItem title=\(expected)") { actual in
            guard let bar = try attribute(application, kAXExtrasMenuBarAttribute),
                  CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
            let items = try children(bar as! AXUIElement)
            actual = try items.map(describe).joined(separator: ",")
            guard let item = try items.first(where: { try matches($0, role: kAXMenuBarItemRole, title: expected) }),
                  let frame = try onScreen(item), try centerHits(item, frame: frame, actual: &actual) else { return nil }
            return item
        }
    }

    func open(_ item: AXUIElement) throws {
        try wait("before-press", expected: "closed menu") { actual -> Void? in
            let nodes = try children(item)
            if nodes.isEmpty {
                actual = "no attached menu"
                return ()
            }
            guard nodes.count == 1, let menu = nodes.first, try role(menu) == kAXMenuRole,
                  let size = try sizeOf(menu) else {
                actual = "unknown menu state"
                return nil
            }
            guard size == .zero else {
                throw RunnerError.assertionFailed("before-press expected=closed actual=menu-size-\(size)")
            }
            actual = "menu size=\(size)"
            return ()
        }
        // Timeouts are scoped to each AX object, including the actual press target.
        AXUIElementSetMessagingTimeout(item, 0.15)
        let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
        print("STEP_START name=open-menu press=\(result.rawValue)")
        // AppKit may still be tracking the menu when AXPress times out.
        try checkAccess(result, operation: "AXPress")
        guard result == .success || result == .cannotComplete else {
            try StatusItemMenuE2E.requireDesktop()
            throw RunnerError.assertionFailed("open-menu expected=AXPress actual=\(result.rawValue)")
        }
    }

    func visibleQuit(in item: AXUIElement, title: String) throws -> AXUIElement {
        try wait("open-menu", expected: "visible AXMenu > enabled AXMenuItem title=\(title)") { actual in
            guard let menu = try children(item).first(where: { try role($0) == kAXMenuRole }),
                  let bounds = try onScreen(menu) else {
                actual = "no on-screen AXMenu"
                return nil
            }
            let entries = try children(menu)
            actual = try entries.map(describe).joined(separator: ",")
            let candidates = try entries.filter { try matches($0, role: kAXMenuItemRole, title: title) }
            guard candidates.count == 1, let quit = candidates.first, try children(quit, allowLeaf: true).isEmpty,
                  let frame = try onScreen(quit), bounds.contains(frame),
                  try centerHits(quit, frame: frame, actual: &actual) else { return nil }
            return quit
        }
    }

    func pressQuitAndExpectExit(_ quit: AXUIElement) throws {
        try StatusItemMenuE2E.requireDesktop()
        let pid = process.processIdentifier
        let timeout = AXUIElementSetMessagingTimeout(quit, 1)
        try checkAccess(timeout, operation: "quit-timeout")
        guard timeout == .success else {
            throw RunnerError.assertionFailed("quit-timeout pid=\(pid) expected=success actual=\(timeout.rawValue)")
        }
        guard process.isRunning else {
            throw RunnerError.assertionFailed("before-quit pid=\(pid) expected=running actual=exited status=\(process.terminationStatus)")
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        let result = AXUIElementPerformAction(quit, kAXPressAction as CFString)
        try checkAccess(result, operation: "quit-AXPress")
        print("STEP_START name=quit-exit pid=\(pid) AXPress=\(result.rawValue)")
        // A lost reply can precede normal exit. Observe before cleanup, never press twice.
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.025)
        }
        let timedOut = ProcessInfo.processInfo.systemUptime > deadline || process.isRunning
        let actual: String
        if timedOut {
            actual = "timeout"
        } else {
            let reason = process.terminationReason == .exit ? "exit" : "signal"
            actual = "\(reason)(\(process.terminationStatus))"
        }
        guard result == .success else {
            try StatusItemMenuE2E.requireDesktop()
            let detail = "expected=success actual=\(result.rawValue) observed=\(actual)"
            throw RunnerError.assertionFailed("quit-AXPress pid=\(pid) \(detail)")
        }
        guard !timedOut, process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw RunnerError.assertionFailed("quit-exit pid=\(pid) expected=exit(0)-within-4s actual=\(actual)")
        }
        print("STEP_PASS name=quit-exit pid=\(pid) AXPress=success actual=\(actual)")
    }

    // A closed menu can expose the full AX subtree. Hit-test against this child only.
    private func centerHits(_ element: AXUIElement, frame: CGRect, actual: inout String) throws -> Bool {
        var hit: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(application, Float(frame.midX), Float(frame.midY), &hit)
        try checkAccess(result, operation: "hit-test")
        let same = result == .success && hit.map { CFEqual($0, element) } == true
        actual += " frame=\(frame) hit=\(result.rawValue) same=\(same)"
        return same
    }

    private struct ReadFailure: Error {
        let detail: String
    }

    private func wait<T>(_ step: String, expected: String, observe: (inout String) throws -> T?) throws -> T {
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        var actual = "missing"
        repeat {
            try StatusItemMenuE2E.requireDesktop()
            guard process.isRunning else {
                throw RunnerError.assertionFailed("\(step) expected=\(expected) actual=exited status=\(process.terminationStatus)")
            }
            do {
                if let value = try observe(&actual) {
                    print("STEP_PASS name=\(step) expected=\(expected) actual=\(actual)")
                    return value
                }
            } catch let failure as ReadFailure {
                actual = failure.detail
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw RunnerError.assertionFailed("\(step) expected=\(expected) actual=\(actual)")
    }

    private func matches(_ element: AXUIElement, role expectedRole: String, title: String) throws -> Bool {
        var pid: pid_t = 0
        let result = AXUIElementGetPid(element, &pid)
        try checkAccess(result, operation: "AXUIElementGetPid")
        return try result == .success && pid == process.processIdentifier
            && role(element) == expectedRole && attribute(element, kAXTitleAttribute, optional: true) as? String == title
            && attribute(element, kAXEnabledAttribute) as? Bool == true
    }

    private func describe(_ element: AXUIElement) throws -> String {
        let name = try attribute(element, kAXTitleAttribute, optional: true) as? String ?? "<missing>"
        let enabled = try attribute(element, kAXEnabledAttribute) as? Bool == true
        return "\(try role(element)) title=\(name) enabled=\(enabled)"
    }

    private func role(_ element: AXUIElement) throws -> String {
        try attribute(element, kAXRoleAttribute) as? String ?? "-"
    }

    private func children(_ element: AXUIElement, allowLeaf: Bool = false) throws -> [AXUIElement] {
        guard let value = try attribute(element, kAXChildrenAttribute, optional: allowLeaf) else { return [] }
        guard let children = value as? [AXUIElement] else {
            throw ReadFailure(detail: "invalid AXChildren array")
        }
        return children
    }

    private func checkAccess(_ result: AXError, operation: String) throws {
        if result == .apiDisabled {
            throw RunnerError.desktopBlocked("expected=runner-Accessibility actual=apiDisabled operation=\(operation)")
        }
    }

    private func attribute(_ element: AXUIElement, _ name: String, optional: Bool = false) throws -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementSetMessagingTimeout(element, 0.25)
        let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        try checkAccess(result, operation: name)
        if optional && (result == .noValue || result == .attributeUnsupported) { return nil }
        guard result == .success, let value else {
            throw ReadFailure(detail: "attribute=\(name) AXError=\(result.rawValue)")
        }
        return value
    }

    private func sizeOf(_ element: AXUIElement) throws -> CGSize? {
        var size = CGSize.zero
        guard let value = try attribute(element, kAXSizeAttribute), CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
        return size
    }

    private func onScreen(_ element: AXUIElement) throws -> CGRect? {
        var position = CGPoint.zero
        guard let origin = try attribute(element, kAXPositionAttribute), CFGetTypeID(origin) == AXValueGetTypeID(),
              AXValueGetValue(origin as! AXValue, .cgPoint, &position),
              let size = try sizeOf(element) else { return nil }
        let frame = CGRect(origin: position, size: size)
        guard !frame.isEmpty else { return nil }
        let visible = NSScreen.screens.contains { screen in
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            guard let display = screen.deviceDescription[key] as? CGDirectDisplayID else { return false }
            return CGDisplayBounds(display).contains(frame)
        }
        return visible ? frame : nil
    }
}
