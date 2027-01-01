import AppKit
import ApplicationServices

@MainActor
struct CaptureSettingsE2E {
    private let menu: StatusMenu
    private let title: String
    private let buttons: [String: String]

    static func run(appURL: URL) throws {
        try StatusItemMenuE2E.verifySignature(appURL)
        for language in ["en", "zh-Hans"] {
            try StatusItemMenuE2E.requireDesktop()
            guard NSRunningApplication.runningApplications(withBundleIdentifier: "dev.finepin.app").isEmpty else {
                throw RunnerError.desktopBlocked("expected=no-existing-Finepin actual=already-running")
            }
            let process = Process()
            process.executableURL = appURL.appendingPathComponent("Contents/MacOS/Finepin")
            process.arguments = ["-AppleLanguages", "(\(language))"]
            try process.run()
            let pid = process.processIdentifier
            print("CANDIDATE language=\(language) path=\(appURL.path) pid=\(pid)")
            do {
                let menu = StatusMenu(process: process)
                try menu.waitForCandidate(appURL)
                let settings = CaptureSettingsE2E(menu: menu, chinese: language == "zh-Hans")
                try settings.expectClosed("initial")
                for phase in ["first", "reopen"] {
                    let controls = try settings.open(phase)
                    try settings.close(controls, phase: phase)
                }
            } catch {
                if !StatusItemMenuE2E.cleanUp(process) {
                    fputs("CLEANUP_FAILED pid=\(pid) expected=exited actual=running\n", stderr)
                }
                throw error
            }
            guard StatusItemMenuE2E.cleanUp(process) else {
                throw RunnerError.assertionFailed("CLEANUP_FAILED pid=\(pid) expected=exited actual=running")
            }
        }
    }

    static func runRegion(appURL: URL) throws {
        try RegionCaptureFixture.withCandidate(appURL: appURL, afterExit: { directory in
            try RegionCancelE2E.expectEmpty([URL.desktopDirectory, directory], step: "after-candidate-exit")
        }) { fixture in
            let outputs = [URL.desktopDirectory, fixture.directory]
            try RegionCancelE2E.expectEmpty(outputs, step: "baseline")
            _ = try fixture.prepareGrid(round: 1)

            let settings = CaptureSettingsE2E(menu: StatusMenu(process: fixture.process), chinese: false)
            let controls = try settings.open("region")
            let original = try settings.identity(of: controls.window)
            try fixture.enterFromSettings(.region, button: controls.region, settings: controls.window)
            try fixture.escapeOverlay()
            let restored = try settings.check("after-escape", restoring: original)
            try RegionCancelE2E.expectEmpty(outputs, step: "escape-before-selection")

            // The hint is drawn, not exposed to AX. Prove the waiting panel accepts a selection.
            try fixture.enterFromSettings(.region, button: restored.region, settings: restored.window)
            try fixture.dragAndCheckSettingsSelection()
            try fixture.escapeOverlay()
            let final = try settings.check("after-selection-escape", restoring: original)
            try settings.close(final, phase: "after-selection-escape")
            try RegionCancelE2E.expectEmpty(outputs, step: "cancel-settings-region")
        }
    }

    static func runFullScreen(appURL: URL) throws {
        try RegionCaptureFixture.withCandidate(appURL: appURL, afterExit: { directory in
            try RegionCancelE2E.expectEmpty([URL.desktopDirectory, directory], step: "after-candidate-exit")
        }) { fixture in
            let outputs = [URL.desktopDirectory, fixture.directory]
            try RegionCancelE2E.expectEmpty(outputs, step: "baseline")
            _ = try fixture.prepareGrid(round: 1)

            let settings = CaptureSettingsE2E(menu: StatusMenu(process: fixture.process), chinese: false)
            let controls = try settings.open("full-screen")
            let original = try settings.identity(of: controls.window)
            let full = fixture.displaySize
            try fixture.enterFromSettings(.fullScreen, button: controls.fullScreen, settings: controls.window)
            try fixture.expectScreenSelection(full, step: "automatic-full-screen")

            try fixture.dragBottomRightCorner(inwardX: 150, inwardY: 115)
            try fixture.expectScreenSelection(CGSize(width: full.width - 150, height: full.height - 115),
                                              step: "reduced-full-screen")
            try fixture.escapeOverlay()
            let restored = try settings.check("after-full-screen-escape", restoring: original)
            try settings.close(restored, phase: "after-full-screen-escape")
            try RegionCancelE2E.expectEmpty(outputs, step: "cancel-settings-full-screen")
        }
    }

    static func runFullScreenEditor(appURL: URL) throws {
        try RegionCaptureFixture.withCandidate(appURL: appURL, destination: .editor, afterExit: { directory in
            try RegionCancelE2E.expectEmpty([URL.desktopDirectory, directory], step: "after-candidate-exit")
        }) { fixture in
            let outputs = [URL.desktopDirectory, fixture.directory]
            try RegionCancelE2E.expectEmpty(outputs, step: "baseline")
            _ = try fixture.prepareGrid(round: 1)

            let settings = CaptureSettingsE2E(menu: StatusMenu(process: fixture.process), chinese: false)
            let controls = try settings.open("full-screen-editor")
            let original = try settings.identity(of: controls.window)
            let size = fixture.displaySize
            guard let width = Int(exactly: size.width * fixture.scale),
                  let height = Int(exactly: size.height * fixture.scale) else {
                throw RunnerError.desktopBlocked("expected=integral-screen-pixels actual=\(size) scale=\(fixture.scale)")
            }
            try fixture.pressSettingsEntry(.fullScreen, button: controls.fullScreen, settings: controls.window,
                                           expecting: "Open in Editor")
            let title = "Finepin Editor · \(width) × \(height) px"
            let editor = try settings.waitForEditor(fixture, replacing: controls.window, title: title)
            try settings.pressEditorSaveAs(editor)
            try fixture.cancelEditorSavePanel(in: editor.window)
            try RegionCancelE2E.expectEmpty(outputs, step: "after-editor-save-cancel")
            let resumed = try settings.waitForEditor(fixture, replacing: controls.window, title: title,
                                                     restoring: editor.window)
            try settings.press(resumed.close, step: "close-full-screen-editor")
            let restored = try settings.check("after-editor-close", restoring: original)
            try settings.close(restored, phase: "after-editor-close")
            try RegionCancelE2E.expectEmpty(outputs, step: "after-editor-close")
        }
    }

    private init(menu: StatusMenu, chinese: Bool) {
        self.menu = menu
        title = chinese ? "设置" : "Settings"
        buttons = [
            "settings.capture.region": chinese ? "区域截图" : "Capture Region",
            "settings.capture.window": chinese ? "窗口截图" : "Capture Window",
            "settings.capture.fullScreen": chinese ? "全屏截图" : "Capture Full Screen"
        ]
    }

    private struct Controls {
        let window: AXUIElement
        let region: AXUIElement
        let fullScreen: AXUIElement
        let close: AXUIElement
    }

    private func open(_ phase: String) throws -> Controls {
        let item = try menu.statusItem(expected: "Finepin")
        try menu.open(item)
        let settings = try menu.visibleEntry(in: item, title: title + "…")
        try press(settings, step: "\(phase)-open-settings")

        return try check(phase)
    }

    private typealias WindowIdentity = (window: AXUIElement, number: CGWindowID)

    // orderOut can invalidate the AX reference. Track the WindowServer number
    // across capture, and still require AX focus and ownership within each observation.
    private func identity(of window: AXUIElement) throws -> WindowIdentity {
        let number = try stableWindowNumber(of: window)
        print("STEP_PASS name=settings-identity pid=\(menu.process.processIdentifier) original=\(number)")
        return (window, number)
    }

    // AX can expose the final frame while WindowServer is still animating the window.
    private func stableWindowNumber(of window: AXUIElement) throws -> CGWindowID {
        let pid = menu.process.processIdentifier
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        var previous: (number: CGWindowID, bounds: CGRect)?
        var stable = 0
        var lastGeometry = ""
        return try menu.wait("settings-geometry", expected: "three stable candidate window hits") { actual in
            let prior = previous
            previous = nil
            guard let windows = try menu.attribute(menu.application, kAXWindowsAttribute) as? [AXUIElement],
                  windows.count == 1, CFEqual(windows[0], window), try owned(window),
                  try menu.attribute(menu.application, kAXFrontmostAttribute) as? Bool == true,
                  let focused = try menu.attribute(menu.application, kAXFocusedWindowAttribute), CFEqual(focused, window),
                  let bounds = try menu.onScreen(window) else {
                actual = "expected-single-focused-settings-window"
                return nil
            }

            let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
            let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
            let own = list.compactMap { item -> (CGWindowID, CGRect)? in
                guard item[kCGWindowOwnerPID as String] as? Int == Int(pid),
                      let number = item[kCGWindowNumber as String] as? CGWindowID,
                      let frame = item[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: frame) else { return nil }
                return (number, rect)
            }
            let matches = own.filter { $0.1 == bounds }
            let point = CGPoint(x: bounds.midX, y: CGDisplayBounds(CGMainDisplayID()).height - bounds.midY)
            let front = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
            let hit = matches.count == 1 && matches[0].0 != kCGNullWindowID && Int(matches[0].0) == front
            let geometry = "pid=\(pid) ax=\(bounds) candidate=\(own) exact=\(matches.count) hit=\(hit)"
            if lastGeometry != geometry {
                print("SETTINGS_GEOMETRY \(geometry)")
                lastGeometry = geometry
            }
            if hit, let (number, frame) = matches.first {
                stable = prior?.number == number && prior?.bounds == frame ? stable + 1 : 1
                previous = (number, frame)
                if stable == 3 {
                    actual = "\(geometry) stable=\(stable)"
                    return number
                }
            } else {
                stable = 0
            }
            actual = "\(geometry) stable=\(stable)"
            if ProcessInfo.processInfo.systemUptime >= deadline {
                throw RunnerError.desktopBlocked("settings-identity expected=unique-stable-window actual=\(actual)")
            }
            return nil
        }
    }

    private func check(_ phase: String, restoring original: WindowIdentity? = nil) throws -> Controls {
        try menu.wait("\(phase)-settings", expected: "\(title) enabled AXPress buttons=\(buttons)") { actual -> Controls? in
            guard let windows = try menu.attribute(menu.application, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
            actual = "windows=\(windows.count)"
            guard windows.count == 1, let window = windows.first, try owned(window),
                  try menu.role(window) == kAXWindowRole,
                  try menu.attribute(window, kAXTitleAttribute) as? String == title,
                  try menu.attribute(menu.application, kAXFrontmostAttribute) as? Bool == true,
                  let focused = try menu.attribute(menu.application, kAXFocusedWindowAttribute), CFEqual(focused, window),
                  let bounds = try menu.onScreen(window) else { return nil }

            if let original {
                let current = try stableWindowNumber(of: window)
                actual += " original=\(original.number) current=\(current) sameAX=\(CFEqual(window, original.window))"
                guard current == original.number else {
                    actual += " replaced-settings-window"
                    return nil
                }
            }
            var found: [String: String] = [:]
            var region: AXUIElement?
            var fullScreen: AXUIElement?
            for (button, id, label) in try captureButtons(in: window) {
                actual += " \(id)=\(label)"
                guard found[id] == nil, buttons[id] == label,
                      try usable(button, in: window, bounds: bounds, actual: &actual) else { return nil }
                found[id] = label
                if id == "settings.capture.region" { region = button }
                if id == "settings.capture.fullScreen" { fullScreen = button }
            }
            guard found == buttons, let region, let fullScreen else { return nil }

            guard let close = try closeButton(in: window, bounds: bounds, actual: &actual) else { return nil }
            return Controls(window: window, region: region, fullScreen: fullScreen, close: close)
        }
    }

    private struct EditorControls {
        let window: AXUIElement
        let saveAs: AXUIElement
        let close: AXUIElement
    }

    static func regionEditor(_ fixture: RegionCaptureFixture, replacing overlay: AXUIElement,
                             title: String) throws -> (window: AXUIElement, saveAs: AXUIElement) {
        let controls = CaptureSettingsE2E(menu: StatusMenu(process: fixture.process), chinese: false)
        let editor = try controls.waitForEditor(fixture, replacing: overlay, title: title, step: "region-editor")
        return (editor.window, editor.saveAs)
    }

    private func waitForEditor(_ fixture: RegionCaptureFixture, replacing source: AXUIElement,
                               title: String, restoring original: AXUIElement? = nil,
                               step: String = "full-screen-editor") throws -> EditorControls {
        let expected = "focused \(title), Screenshot canvas, enabled output.saveAs"
        var firstEditor = original
        return try menu.wait(step, expected: expected, seconds: 8) { actual in
            let windows = try fixture.captureWindows()
            actual = "windows=\(windows.count)"
            for window in windows where !CFEqual(window, source) {
                if let firstEditor, !CFEqual(window, firstEditor) {
                    throw RunnerError.assertionFailed("\(step) expected=one-editor actual=another-window")
                }
                firstEditor = window
                let observed = try menu.attribute(window, kAXTitleAttribute, optional: true) as? String
                actual += " title=\(observed ?? "<untitled>")"
                guard observed == title else {
                    throw RunnerError.assertionFailed("\(step) expected=\(expected) actual=\(actual)")
                }
            }
            guard windows.count == 1, let editor = windows.first, !CFEqual(editor, source),
                  try owned(editor), try menu.role(editor) == kAXWindowRole,
                  try menu.attribute(menu.application, kAXFrontmostAttribute) as? Bool == true,
                  let focused = try menu.attribute(menu.application, kAXFocusedWindowAttribute), CFEqual(focused, editor),
                  let bounds = try menu.onScreen(editor) else { return nil }

            var canvas: AXUIElement?
            var saveAs: AXUIElement?
            try editorControls(in: editor, canvas: &canvas, saveAs: &saveAs)
            actual += " canvas=\(canvas != nil) output.saveAs=\(saveAs != nil)"
            guard let canvas, try owned(canvas),
                  let owner = try menu.attribute(canvas, kAXWindowAttribute), CFEqual(owner, editor),
                  let frame = try menu.onScreen(canvas), bounds.contains(frame),
                  try menu.centerHits(canvas, frame: frame, actual: &actual) else { return nil }
            // A new editor already has a title and canvas. Output is disabled until it accepts the document.
            guard let saveAs, try owned(saveAs),
                  let owner = try menu.attribute(saveAs, kAXWindowAttribute), CFEqual(owner, editor),
                  let buttonFrame = try menu.onScreen(saveAs), bounds.contains(buttonFrame) else { return nil }
            let enabled = try menu.attribute(saveAs, kAXEnabledAttribute) as? Bool == true
            actual += " output.saveAs enabled=\(enabled)"
            var actions: CFArray?
            let result = AXUIElementCopyActionNames(saveAs, &actions)
            actual += " actionsAXError=\(result.rawValue) actions=\(String(describing: actions as? [String]))"
            try menu.checkAccess(result, operation: "editor-save-as-actions")
            let hit = try menu.centerHits(saveAs, frame: buttonFrame, actual: &actual)
            guard enabled, hit, let close = try closeButton(in: editor, bounds: bounds, actual: &actual) else { return nil }
            return EditorControls(window: editor, saveAs: saveAs, close: close)
        }
    }

    private func pressEditorSaveAs(_ editor: EditorControls) throws {
        guard try menu.attribute(menu.application, kAXFrontmostAttribute) as? Bool == true,
              let focused = try menu.attribute(menu.application, kAXFocusedWindowAttribute), CFEqual(focused, editor.window),
              let owner = try menu.attribute(editor.saveAs, kAXWindowAttribute), CFEqual(owner, editor.window),
              try menu.attribute(editor.saveAs, kAXEnabledAttribute) as? Bool == true else {
            throw RunnerError.assertionFailed("editor-save-as expected=focused-enabled-target actual=lost-target")
        }
        // The action list is diagnostic. Send one AXPress outside polling and require the resulting sheet.
        try press(editor.saveAs, step: "editor-save-as")
    }

    private func editorControls(in node: AXUIElement, canvas: inout AXUIElement?, saveAs: inout AXUIElement?) throws {
        for child in try menu.children(node, allowLeaf: true) {
            switch try menu.role(child) {
            case kAXImageRole:
                if try menu.attribute(child, kAXDescriptionAttribute, optional: true) as? String == "Screenshot canvas" {
                    guard canvas == nil else { throw RunnerError.assertionFailed("editor duplicate-canvas") }
                    canvas = child
                }
            case kAXButtonRole:
                if try menu.attribute(child, kAXIdentifierAttribute, optional: true) as? String == "output.saveAs" {
                    guard saveAs == nil else { throw RunnerError.assertionFailed("editor duplicate-save-as") }
                    saveAs = child
                }
            case kAXSheetRole:
                throw RunnerError.assertionFailed("editor expected=no-sheet actual=sheet")
            default:
                try editorControls(in: child, canvas: &canvas, saveAs: &saveAs)
            }
        }
    }

    private func closeButton(in window: AXUIElement, bounds: CGRect, actual: inout String) throws -> AXUIElement? {
        actual += " close"
        guard let value = try menu.attribute(window, kAXCloseButtonAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let close = value as! AXUIElement
        guard try menu.role(close) == kAXButtonRole,
              try menu.attribute(close, kAXSubroleAttribute) as? String == kAXCloseButtonSubrole,
              try usable(close, in: window, bounds: bounds, actual: &actual) else { return nil }
        return close
    }

    private func close(_ controls: Controls, phase: String) throws {
        try press(controls.close, step: "\(phase)-close-settings")
        try expectClosed(phase)
    }

    private func expectClosed(_ phase: String) throws {
        try menu.wait("\(phase)-closed", expected: "windows=0") { actual -> Void? in
            guard let windows = try menu.attribute(menu.application, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
            actual = "windows=\(windows.count)"
            return windows.isEmpty ? () : nil
        }
    }

    private typealias CaptureButton = (element: AXUIElement, id: String, label: String)

    // The settings document may be wrapped in a scroll view on smaller displays.
    private func captureButtons(in node: AXUIElement) throws -> [CaptureButton] {
        var result: [CaptureButton] = []
        for child in try menu.children(node, allowLeaf: true) {
            if try menu.role(child) == kAXButtonRole {
                let id = try menu.attribute(child, kAXIdentifierAttribute, optional: true) as? String ?? ""
                let label = try menu.attribute(child, kAXTitleAttribute, optional: true) as? String ?? ""
                if id.hasPrefix("settings.capture.") || buttons.values.contains(label) {
                    result.append((child, id, label))
                }
            } else {
                result += try captureButtons(in: child)
            }
        }
        return result
    }

    private func owned(_ element: AXUIElement) throws -> Bool {
        var pid: pid_t = 0
        let result = AXUIElementGetPid(element, &pid)
        try menu.checkAccess(result, operation: "settings-pid")
        return result == .success && pid == menu.process.processIdentifier
    }

    // Query the actions without starting a capture or changing any preference.
    private func usable(_ button: AXUIElement, in window: AXUIElement, bounds: CGRect, actual: inout String) throws -> Bool {
        guard try owned(button), let owner = try menu.attribute(button, kAXWindowAttribute), CFEqual(owner, window),
              let frame = try menu.onScreen(button), bounds.contains(frame) else { return false }
        let enabled = try menu.attribute(button, kAXEnabledAttribute) as? Bool == true
        var actions: CFArray?
        let result = AXUIElementCopyActionNames(button, &actions)
        try menu.checkAccess(result, operation: "settings-actions")
        let pressable = result == .success && (actions as? [String])?.contains(kAXPressAction) == true
        actual += " enabled=\(enabled) pressable=\(pressable)"
        return try enabled && pressable && menu.centerHits(button, frame: frame, actual: &actual)
    }

    private func press(_ element: AXUIElement, step: String) throws {
        try StatusItemMenuE2E.requireDesktop()
        guard menu.process.isRunning, try owned(element) else {
            throw RunnerError.assertionFailed("\(step) expected=live-candidate actual=lost-target")
        }
        // The first open also constructs the entire settings view on the app's main thread.
        let timeout = AXUIElementSetMessagingTimeout(element, 4)
        try menu.checkAccess(timeout, operation: step)
        guard timeout == .success else {
            throw RunnerError.assertionFailed("\(step) expected=AX-timeout-set actual=\(timeout.rawValue)")
        }
        let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        try menu.checkAccess(result, operation: step)
        guard result == .success else {
            throw RunnerError.assertionFailed("\(step) expected=AXPress-success actual=\(result.rawValue)")
        }
        print("STEP_PASS name=\(step) AXPress=success")
    }
}
