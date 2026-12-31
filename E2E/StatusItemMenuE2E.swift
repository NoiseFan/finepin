import AppKit
import ApplicationServices
import Security

@MainActor
enum StatusItemMenuE2E {
    static func run(appURL: URL) throws {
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
                try menu.expectVisibleQuit(in: item, title: expectedQuit)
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
            guard let bar = attribute(application, kAXExtrasMenuBarAttribute),
                  CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
            let items = children(bar as! AXUIElement)
            actual = items.map(describe).joined(separator: ",")
            guard let item = items.first(where: { matches($0, role: kAXMenuBarItemRole, title: expected) }),
                  let frame = onScreen(item), centerHits(item, frame: frame, actual: &actual) else { return nil }
            return item
        }
    }

    func open(_ item: AXUIElement) throws {
        try StatusItemMenuE2E.requireDesktop()
        guard process.isRunning else { throw RunnerError.assertionFailed("open-menu expected=running actual=exited") }
        guard !children(item).contains(where: { role($0) == kAXMenuRole && onScreen($0) != nil }) else {
            throw RunnerError.assertionFailed("open-menu expected=closed-before-press actual=visible")
        }
        // Timeouts are scoped to each AX object, including the actual press target.
        AXUIElementSetMessagingTimeout(item, 0.15)
        let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
        print("STEP_START name=open-menu press=\(result.rawValue)")
        // AppKit may still be tracking the menu when AXPress times out.
        guard result == .success || result == .cannotComplete else {
            try StatusItemMenuE2E.requireDesktop()
            throw RunnerError.assertionFailed("open-menu expected=AXPress actual=\(result.rawValue)")
        }
    }

    func expectVisibleQuit(in item: AXUIElement, title: String) throws {
        try wait("open-menu", expected: "visible AXMenu > enabled AXMenuItem title=\(title)") { actual -> Void? in
            guard let menu = children(item).first(where: { role($0) == kAXMenuRole }),
                  let bounds = onScreen(menu) else {
                actual = "no on-screen AXMenu"
                return nil
            }
            let entries = children(menu)
            actual = entries.map(describe).joined(separator: ",")
            let candidates = entries.filter { matches($0, role: kAXMenuItemRole, title: title) }
            guard candidates.count == 1, let quit = candidates.first, children(quit).isEmpty,
                  let frame = onScreen(quit), bounds.contains(frame),
                  centerHits(quit, frame: frame, actual: &actual) else { return nil }
            return ()
        }
    }

    // A closed menu can expose the full AX subtree. Hit-test against this child only.
    private func centerHits(_ element: AXUIElement, frame: CGRect, actual: inout String) -> Bool {
        var hit: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(application, Float(frame.midX), Float(frame.midY), &hit)
        let same = result == .success && hit.map { CFEqual($0, element) } == true
        actual += " frame=\(frame) hit=\(result.rawValue) same=\(same)"
        return same
    }

    private func wait<T>(_ step: String, expected: String, observe: (inout String) -> T?) throws -> T {
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        var actual = "missing"
        repeat {
            try StatusItemMenuE2E.requireDesktop()
            guard process.isRunning else {
                throw RunnerError.assertionFailed("\(step) expected=\(expected) actual=exited status=\(process.terminationStatus)")
            }
            if let value = observe(&actual) {
                print("STEP_PASS name=\(step) expected=\(expected) actual=\(actual)")
                return value
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw RunnerError.assertionFailed("\(step) expected=\(expected) actual=\(actual)")
    }

    private func matches(_ element: AXUIElement, role expectedRole: String, title: String) -> Bool {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success && pid == process.processIdentifier
            && role(element) == expectedRole && attribute(element, kAXTitleAttribute) as? String == title
            && attribute(element, kAXEnabledAttribute) as? Bool == true
    }

    private func describe(_ element: AXUIElement) -> String {
        let name = attribute(element, kAXTitleAttribute) as? String ?? "<missing>"
        let enabled = attribute(element, kAXEnabledAttribute) as? Bool == true
        return "\(role(element)) title=\(name) enabled=\(enabled)"
    }

    private func role(_ element: AXUIElement) -> String {
        attribute(element, kAXRoleAttribute) as? String ?? "-"
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementSetMessagingTimeout(element, 0.25)
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }

    private func onScreen(_ element: AXUIElement) -> CGRect? {
        var position = CGPoint.zero
        var size = CGSize.zero
        guard let origin = attribute(element, kAXPositionAttribute), CFGetTypeID(origin) == AXValueGetTypeID(),
              let extent = attribute(element, kAXSizeAttribute), CFGetTypeID(extent) == AXValueGetTypeID(),
              AXValueGetValue(origin as! AXValue, .cgPoint, &position),
              AXValueGetValue(extent as! AXValue, .cgSize, &size) else { return nil }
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
