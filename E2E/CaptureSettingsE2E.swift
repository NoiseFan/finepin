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
            try fixture.enterFromSettings(.region, button: controls.region, settings: controls.window)
            try fixture.escapeOverlay()
            let restored = try settings.check("after-escape", restoring: controls.window)
            try RegionCancelE2E.expectEmpty(outputs, step: "escape-before-selection")

            // The hint is drawn, not exposed to AX. Prove the waiting panel accepts a selection.
            try fixture.enterFromSettings(.region, button: restored.region, settings: restored.window)
            try fixture.dragAndCheckSettingsSelection()
            try fixture.escapeOverlay()
            let final = try settings.check("after-selection-escape", restoring: controls.window)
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
            let full = fixture.displaySize
            try fixture.enterFromSettings(.fullScreen, button: controls.fullScreen, settings: controls.window)
            try fixture.expectScreenSelection(full, step: "automatic-full-screen")

            try fixture.dragBottomRightCorner(inwardX: 150, inwardY: 115)
            try fixture.expectScreenSelection(CGSize(width: full.width - 150, height: full.height - 115),
                                              step: "reduced-full-screen")
            try fixture.escapeOverlay()
            let restored = try settings.check("after-full-screen-escape", restoring: controls.window)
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
            let size = fixture.displaySize
            guard let width = Int(exactly: size.width * fixture.scale),
                  let height = Int(exactly: size.height * fixture.scale) else {
                throw RunnerError.desktopBlocked("expected=integral-screen-pixels actual=\(size) scale=\(fixture.scale)")
            }
            try fixture.pressSettingsEntry(.fullScreen, button: controls.fullScreen, settings: controls.window,
                                           expecting: "Open in Editor")
            let close = try settings.waitForEditor(fixture, replacing: controls.window,
                                                   title: "Finepin Editor · \(width) × \(height) px")
            try settings.press(close, step: "close-full-screen-editor")
            let restored = try settings.check("after-editor-close", restoring: controls.window)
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

    private func check(_ phase: String, restoring original: AXUIElement? = nil) throws -> Controls {
        try menu.wait("\(phase)-settings", expected: "\(title) enabled AXPress buttons=\(buttons)") { actual -> Controls? in
            guard let windows = try menu.attribute(menu.application, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
            actual = "windows=\(windows.count)"
            guard windows.count == 1, let window = windows.first, try owned(window),
                  try menu.role(window) == kAXWindowRole,
                  try menu.attribute(window, kAXTitleAttribute) as? String == title,
                  try menu.attribute(menu.application, kAXFrontmostAttribute) as? Bool == true,
                  let focused = try menu.attribute(menu.application, kAXFocusedWindowAttribute), CFEqual(focused, window),
                  let bounds = try menu.onScreen(window) else { return nil }

            if let original, !CFEqual(window, original) {
                actual += " replaced-settings-window"
                return nil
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

    private func waitForEditor(_ fixture: RegionCaptureFixture, replacing settings: AXUIElement,
                               title: String) throws -> AXUIElement {
        let expected = "focused \(title), Screenshot canvas, enabled output.saveAs"
        var firstEditor: AXUIElement?
        return try menu.wait("full-screen-editor", expected: expected, seconds: 8) { actual in
            let windows = try fixture.captureWindows()
            actual = "windows=\(windows.count)"
            for window in windows where !CFEqual(window, settings) {
                if let firstEditor, !CFEqual(window, firstEditor) {
                    throw RunnerError.assertionFailed("full-screen-editor expected=one-editor actual=another-window")
                }
                firstEditor = window
                let observed = try menu.attribute(window, kAXTitleAttribute, optional: true) as? String
                actual += " title=\(observed ?? "<untitled>")"
                guard observed == title else {
                    throw RunnerError.assertionFailed("full-screen-editor expected=\(expected) actual=\(actual)")
                }
            }
            guard windows.count == 1, let editor = windows.first, !CFEqual(editor, settings),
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
            guard let saveAs, try usable(saveAs, in: editor, bounds: bounds, actual: &actual) else { return nil }
            return try closeButton(in: editor, bounds: bounds, actual: &actual)
        }
    }

    private func editorControls(in node: AXUIElement, canvas: inout AXUIElement?, saveAs: inout AXUIElement?) throws {
        for child in try menu.children(node, allowLeaf: true) {
            switch try menu.role(child) {
            case kAXImageRole:
                if try menu.attribute(child, kAXDescriptionAttribute, optional: true) as? String == "Screenshot canvas" {
                    canvas = child
                }
            case kAXButtonRole:
                if try menu.attribute(child, kAXIdentifierAttribute, optional: true) as? String == "output.saveAs" {
                    saveAs = child
                }
            case kAXSheetRole:
                throw RunnerError.assertionFailed("full-screen-editor expected=no-sheet actual=sheet")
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
