import AppKit
import ApplicationServices

@MainActor
final class RegionCaptureFixture {
    // The two phases use fresh candidates and directories but one AppKit host.
    private static let fixtureApplication: NSApplication = {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        return app
    }()

    private let menu: StatusMenu
    private let window: FixtureWindow
    private let screen: NSScreen
    private var overlay: AXUIElement?
    private var clickedOverlayNumber: Int?
    private var draggedOverlayNumber: Int?
    private var lastCanvasHit: String?
    private var editorSheet: (editor: AXUIElement, panel: AXUIElement, field: AXUIElement, name: String)?
    private(set) var selectionFrames: SelectionFrames?
    let guardedSavePanel: Bool
    private let directoryFD: Int32?

    func verifyOutputDirectory() throws {
        guard let directoryFD else {
            throw RunnerError.desktopBlocked("save-directory expected=protected-directory actual=missing-handle")
        }
        try Self.verifyDirectory(directoryFD, at: directory)
    }

    private static func verifyPrivateTempRoot() throws {
        var root = stat()
        guard lstat("/private/tmp", &root) == 0, root.st_uid == 0,
              (root.st_mode & S_IFMT) == S_IFDIR, (root.st_mode & S_ISVTX) != 0 else {
            throw RunnerError.desktopBlocked("save-directory expected=sticky-temporary-root actual=unverified")
        }
    }

    private static func verifyDirectory(_ descriptor: Int32, at url: URL) throws {
        try verifyPrivateTempRoot()
        var opened = stat()
        var current = stat()
        guard url.deletingLastPathComponent().path == "/private/tmp",
              url.lastPathComponent.wholeMatch(of: /^AX6-[a-f0-9]{24}$/) != nil,
              fstat(descriptor, &opened) == 0, lstat(url.path, &current) == 0,
              (current.st_mode & S_IFMT) == S_IFDIR, current.st_mode & 0o7777 == 0o700, current.st_uid == geteuid(),
              opened.st_dev == current.st_dev,
              opened.st_ino == current.st_ino else {
            throw RunnerError.desktopBlocked("save-directory expected=original-directory actual=unverified")
        }
    }

    private(set) var verifiedOutputs: [String: Data] = [:]

    // Refuse existing names, including dangling symlinks, relative to the
    // held directory rather than a second absolute-path lookup.
    func requireNewOutput(_ filename: String) throws {
        try verifyOutputDirectory()
        var item = stat()
        guard let directoryFD, filename.wholeMatch(of: /^[A-Za-z0-9-]+\.png$/) != nil,
              fstatat(directoryFD, filename, &item, AT_SYMLINK_NOFOLLOW) == -1, errno == ENOENT else {
            throw RunnerError.desktopBlocked("save-target expected=unused-PNG-name actual=unverified")
        }
    }

    func recordOutput(_ data: Data, name: String) {
        verifiedOutputs[name] = data
    }

    private func reportPrivateOutputs() throws {
        try verifyOutputDirectory()
        try RegionSavePNGE2E.checkPreviousFiles(directory, previous: verifiedOutputs)
        print("SAVE_CHECK previous=\(verifiedOutputs.count) unchanged=true")
        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        print("SAVE_CHECK entries=\(entries.count) expected=\(Set(entries) == Set(verifiedOutputs.keys))")
    }

    struct SelectionFrames: Equatable {
        let saveButton: CGRect
        let widthField: CGRect
        let heightField: CGRect
    }

    let directory: URL
    private(set) var selection: CGRect
    var process: Process { menu.process }
    var application: AXUIElement { menu.application }
    var scale: CGFloat { screen.backingScaleFactor }

    enum Destination: String { case quickActions, editor }

    static func withCandidate(appURL: URL, selectionOffset: CGPoint = .zero, destination: Destination = .quickActions,
                              guardedSavePanel: Bool = false, strictCleanup: Bool = false,
                              processEnvironment: [String: String] = [:],
                              afterExit: (URL) throws -> Void = { _ in },
                              _ body: (RegionCaptureFixture) throws -> Void) throws {
        try StatusItemMenuE2E.verifySignature(appURL)
        guard ProcessInfo.processInfo.environment["FINEPIN_AUTHORIZED_FIXTURE_DESKTOP"] == "1" else {
            throw RunnerError.desktopBlocked("expected=authorized-isolated-synthetic-desktop actual=not-authorized")
        }
        try StatusItemMenuE2E.requireDesktop()
        guard CGPreflightPostEventAccess(), NSScreen.screens.count == 1, let screen = NSScreen.screens.first,
              screen.frame.width >= 1024, screen.frame.height >= 768,
              NSRunningApplication.runningApplications(withBundleIdentifier: "dev.finepin.app").isEmpty else {
            throw RunnerError.desktopBlocked("expected=post-events,single-1024x768-or-larger-display,no-existing-Finepin")
        }

        let app = fixtureApplication
        let directory: URL
        if guardedSavePanel {
            try verifyPrivateTempRoot()
            let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(24)
            directory = URL(fileURLWithPath: "/private/tmp/AX6-\(token)", isDirectory: true)
        } else {
            directory = URL.temporaryDirectory.appendingPathComponent("AX5-\(UUID().uuidString)", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        // Keep the original inode live until cleanup. Never follow a replacement link.
        let descriptor: Int32?
        if guardedSavePanel {
            let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else {
                fputs("CLEANUP_FAILED directory=unverified-handle\n", stderr)
                throw RunnerError.desktopBlocked("save-directory expected=open-directory actual=unavailable")
            }
            descriptor = fd
        } else {
            descriptor = nil
        }
        let process = Process()
        process.executableURL = appURL.appendingPathComponent("Contents/MacOS/Finepin")
        process.arguments = ["-AppleLanguages", "(en)", "-capture.destination", destination.rawValue]
        process.environment = ProcessInfo.processInfo.environment.merging(processEnvironment) { _, new in new }
        var fixture: RegionCaptureFixture?
        var failure: Error?
        do {
            if let descriptor { try verifyDirectory(descriptor, at: directory) }
            try process.run()
            let session = RegionCaptureFixture(process: process, screen: screen, directory: directory,
                                               guardedSavePanel: guardedSavePanel, directoryFD: descriptor,
                                               selectionOffset: selectionOffset)
            fixture = session
            try session.menu.waitForCandidate(appURL)
            print("CANDIDATE path=\(appURL.path) pid=\(process.processIdentifier) scale=\(session.scale)")
            session.window.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps: true)
            try body(session)
        } catch {
            failure = error
        }

        let candidateExited = fixture == nil || StatusItemMenuE2E.cleanUp(process)
        // A late output from the candidate must be observed before removing the directory.
        if candidateExited, failure == nil {
            do {
                if let descriptor { try verifyDirectory(descriptor, at: directory) }
                try afterExit(directory)
            } catch {
                failure = error
            }
        }
        if let descriptor, failure != nil {
            do {
                guard candidateExited else { throw RunnerError.desktopBlocked("candidate-still-running") }
                try verifyDirectory(descriptor, at: directory)
                let empty = try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty
                try verifyDirectory(descriptor, at: directory)
                print("GO_CHECK afterFailure=true empty=\(empty)")
                do { try fixture?.reportPrivateOutputs() }
                catch { fputs("SAVE_CHECK previous=unverified-or-changed\n", stderr) }
            } catch {
                fputs("GO_CHECK afterFailure=true empty=unverified\n", stderr)
            }
        }
        fixture?.window.close()
        try RegionFixtureCleanup.finish(
            candidateExited: candidateExited, windowClosed: fixture?.window.isVisible != true,
            protectedDirectory: descriptor != nil, failure: failure, strict: strictCleanup,
            removeDirectory: {
                if let descriptor { try verifyDirectory(descriptor, at: directory) }
                try FileManager.default.removeItem(at: directory)
            },
            releaseHandle: { descriptor.map { close($0) == 0 } ?? true },
            report: { message in
                if message.hasPrefix("ORIGINAL_FAILURE") { fputs("\(message)\n", stderr) }
                else if message.hasPrefix("CLEANUP_FAILED") { fputs("\(message) path=\(directory.path)\n", stderr) }
                else { print(message) }
            },
            cleanupError: strictCleanup ? RunnerError.desktopBlocked("CLEANUP_FAILED region-fixture")
                                        : RunnerError.assertionFailed("CLEANUP_FAILED region-fixture")
        )
        print("CLEANUP_PASS region-fixture")
    }

    private init(process: Process, screen: NSScreen, directory: URL, guardedSavePanel: Bool,
                 directoryFD: Int32?, selectionOffset: CGPoint) {
        menu = StatusMenu(process: process)
        self.screen = screen
        self.directory = directory
        self.guardedSavePanel = guardedSavePanel
        self.directoryFD = directoryFD
        let frame = screen.frame
        selection = CGRect(x: floor(frame.midX) - 112, y: floor(frame.midY) - 72, width: 224, height: 144)
            .offsetBy(dx: selectionOffset.x, dy: selectionOffset.y)
        window = FixtureWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.contentView = ColorGrid(frame: frame)
    }

    enum SettingsEntry: String {
        case region, fullScreen

        var step: String { self == .region ? "settings-region" : "settings-full-screen" }
    }

    func pressSettingsEntry(_ entry: SettingsEntry, button: AXUIElement, settings: AXUIElement,
                            expecting destinationTitle: String) throws {
        let step = entry.step
        let identifier = "settings.capture.\(entry.rawValue)"
        try requireSession()
        try menu.wait("\(step)-ready", expected: "focused Settings, \(destinationTitle), \(identifier)") { actual -> Void? in
            guard let destination = try self.find("settings.capture.destination", in: settings),
                  try self.owned(destination), try self.menu.role(destination) == kAXPopUpButtonRole,
                  let value = try self.attribute(destination, kAXValueAttribute) as? String else { return nil }
            actual = "destination=\(value)"
            guard value == destinationTitle, let frame = try self.menu.onScreen(destination),
                  try self.menu.centerHits(destination, frame: frame, actual: &actual),
                  try self.owned(button), let owner = try self.attribute(button, kAXWindowAttribute), CFEqual(owner, settings),
                  try self.attribute(button, kAXIdentifierAttribute) as? String == identifier,
                  try self.attribute(button, kAXEnabledAttribute) as? Bool == true,
                  let buttonFrame = try self.menu.onScreen(button),
                  try self.menu.centerHits(button, frame: buttonFrame, actual: &actual),
                  try self.attribute(self.application, kAXFrontmostAttribute) as? Bool == true,
                  let focused = try self.attribute(self.application, kAXFocusedWindowAttribute),
                  CFEqual(focused, settings) else { return nil }
            return ()
        }

        try requireSession()
        let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
        try checkAccess(result, operation: "\(step)-AXPress")
        print("STEP_START name=\(step) AXPress=\(result.rawValue)")
        // A modal permission alert can outlive the AX reply. Observe once, never press again.
        guard result == .success || result == .cannotComplete else {
            throw RunnerError.assertionFailed("\(step) expected=AXPress actual=\(result.rawValue)")
        }
    }

    func captureWindows() throws -> [AXUIElement] {
        let candidates = try windows()
        for candidate in candidates {
            if try containsPermissionAlert(candidate, depth: 3) {
                throw RunnerError.desktopBlocked("expected=Finepin-Screen-Recording actual=permission-alert")
            }
        }
        return candidates
    }

    func cancelEditorSavePanel(in editor: AXUIElement) throws {
        let (panel, field, name): (AXUIElement, AXUIElement, String) = try menu.wait(
            "editor-save-sheet", expected: "focused sheet with Finepin filename", seconds: 8
        ) { actual in
            guard let panel = try self.sheet(in: editor) else { return nil }
            actual = "sheet-without-matching-focus"
            guard let field = try self.editorFilename(in: panel, editor: editor) else { return nil }
            actual = "unexpected-filename"
            guard let name = try self.attribute(field, kAXValueAttribute, optional: true) as? String,
                  name.wholeMatch(of: /^Finepin-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}(\.png)?$/) != nil else { return nil }
            actual = "focused editor sheet with Finepin filename"
            return (panel, field, name)
        }
        let destination = RegionSaveDestination(self, panel)
        let cancel: AXUIElement = try menu.wait("editor-cancel-button", expected: "unique enabled Cancel on save sheet") { actual in
            let buttons = try destination.visibleControls(in: panel).filter {
                try self.menu.role($0) == kAXButtonRole
                    && self.attribute($0, kAXTitleAttribute, optional: true) as? String == "Cancel"
            }
            actual = "cancel-buttons=\(buttons.count)"
            guard buttons.count == 1, let button = buttons.first, try self.editorSaveChain(button, panel: panel, editor: editor) != nil,
                  let bounds = try self.menu.onScreen(panel), let frame = try self.menu.onScreen(button),
                  bounds.contains(frame) else { return nil }
            actual += " sheet=\(bounds) button=\(frame)"
            if let designated = try self.attribute(panel, kAXCancelButtonAttribute, optional: true),
               !CFEqual(designated, button) {
                throw RunnerError.assertionFailed("editor-cancel-button expected=Cancel actual=conflicting-target")
            }
            if let primary = try self.attribute(panel, kAXDefaultButtonAttribute, optional: true),
               CFEqual(primary, button) {
                throw RunnerError.assertionFailed("editor-cancel-button expected=Cancel actual=default-button")
            }
            return button
        }
        // Revalidate the same sheet and controls immediately before the only action.
        try requireSession()
        guard try owned(editor), let current = try sheet(in: editor), CFEqual(current, panel), try sheet(in: panel) == nil,
              let focused = try editorFilename(in: panel, editor: editor), CFEqual(focused, field),
              try attribute(field, kAXValueAttribute) as? String == name,
              try attribute(cancel, kAXTitleAttribute) as? String == "Cancel",
              try menu.role(cancel) == kAXButtonRole else {
            throw RunnerError.assertionFailed("cancel-editor-save expected=focused-save-sheet actual=lost-target")
        }
        try verifyEditorCancelHit(cancel, panel: panel, editor: editor)
        let timeout = AXUIElementSetMessagingTimeout(cancel, 4)
        try checkAccess(timeout, operation: "editor-cancel-timeout")
        guard timeout == .success else {
            throw RunnerError.assertionFailed("editor-cancel-timeout expected=success actual=\(timeout.rawValue)")
        }
        let result = AXUIElementPerformAction(cancel, kAXPressAction as CFString)
        print("STEP_START name=cancel-editor-save AXPress=\(result.rawValue)")
        try checkAccess(result, operation: "editor-cancel-button")
        guard result == .success else {
            throw RunnerError.assertionFailed("cancel-editor-save expected=AXPress-success actual=\(result.rawValue)")
        }
        try menu.wait("cancel-editor-save", expected: "same focused editor without sheet") { actual -> Void? in
            actual = "sheet-still-present"
            guard try self.sheet(in: editor) == nil else { return nil }
            actual = "sheet-dismissed waiting-for-editor-focus"
            guard try self.attribute(self.application, kAXFrontmostAttribute) as? Bool == true,
                  let focused = try self.attribute(self.application, kAXFocusedWindowAttribute),
                  CFEqual(focused, editor) else { return nil }
            actual = "sheet-dismissed editor-focused"
            return ()
        }
    }

    private func editorSavePanelFocused(_ panel: AXUIElement, editor: AXUIElement) throws -> Bool {
        guard try owned(editor), try owned(panel), try menu.onScreen(panel) != nil,
              let attached = try sheet(in: editor), CFEqual(attached, panel),
              try attribute(application, kAXFrontmostAttribute) as? Bool == true,
              let focused = try attribute(application, kAXFocusedWindowAttribute) else { return false }
        return CFEqual(focused, panel)
    }

    private func editorFilename(in panel: AXUIElement, editor: AXUIElement) throws -> AXUIElement? {
        guard try editorSavePanelFocused(panel, editor: editor),
              let value = try attribute(application, kAXFocusedUIElementAttribute, optional: true),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let field = value as! AXUIElement
        guard try editorSaveChain(field, panel: panel, editor: editor) != nil else {
            throw RunnerError.desktopBlocked("editor-save-sheet expected=verified-field-owner actual=unverified")
        }
        return try menu.role(field) == kAXTextFieldRole ? field : nil
    }

    // A remote save control may omit both AXTopLevelUIElement and AXWindow.
    // Require an unbroken parent chain to this editor's focused sheet.
    private func editorSaveChain(_ control: AXUIElement, panel: AXUIElement, editor: AXUIElement) throws -> [AXUIElement]? {
        guard try editorSavePanelFocused(panel, editor: editor),
              try attribute(control, kAXEnabledAttribute) as? Bool == true else { return nil }
        var chain = [control]
        var node = control
        for _ in 0...6 {
            if let top = try attribute(node, kAXTopLevelUIElementAttribute, optional: true),
               !CFEqual(top, panel) { return nil }
            if let owner = try attribute(node, kAXWindowAttribute, optional: true),
               !CFEqual(owner, editor) { return nil }
            guard let value = try attribute(node, kAXParentAttribute, optional: true),
                  CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            node = value as! AXUIElement
            if CFEqual(node, panel) { return chain + [panel, editor] }
            guard !chain.contains(where: { CFEqual($0, node) }),
                  try [kAXGroupRole, kAXSplitGroupRole, kAXToolbarRole].contains(menu.role(node)) else { return nil }
            chain.append(node)
        }
        return nil
    }

    enum PendingLocationHit: Error { case unavailable }

    private func verifyEditorCancelHit(_ button: AXUIElement, panel: AXUIElement, editor: AXUIElement,
                                       step: String = "editor-cancel-hit", returningFromGo: Bool = false) throws {
        guard let bounds = try menu.onScreen(panel), let frame = try menu.onScreen(button), bounds.contains(frame) else {
            throw RunnerError.desktopBlocked("\(step) expected=button-inside-sheet actual=unverified")
        }
        // Only describe the verified control and its own ancestry. Never inspect a foreign window.
        guard let chain = try editorSaveChain(button, panel: panel, editor: editor) else {
            throw RunnerError.desktopBlocked("\(step) expected=verified-parent-chain actual=unverified")
        }
        let roles = try chain.map { try menu.role($0) }
        var controlPID: pid_t = 0
        guard AXUIElementGetPid(button, &controlPID) == .success else {
            throw RunnerError.desktopBlocked("\(step) expected=known-control-owner actual=unverified")
        }
        var detail = "frame=\(frame) chain=\(roles)"
        var unavailable = 0
        func hit(_ source: AXUIElement, label: String) throws -> (button: Bool, ancestor: Bool) {
            var target: AXUIElement?
            let code = AXUIElementCopyElementAtPosition(source, Float(frame.midX), Float(frame.midY), &target)
            try checkAccess(code, operation: step)
            detail += " \(label)=\(code.rawValue)"
            if code == .notImplemented, target == nil { unavailable += 1 }
            guard code == .success, let target else { return (false, false) }
            if let index = chain.firstIndex(where: { CFEqual($0, target) }) {
                detail += " role=\(roles[index]) index=\(index)"
                return (index == 0, index != 0)
            }
            var pid: pid_t = 0
            guard AXUIElementGetPid(target, &pid) == .success,
                  pid == process.processIdentifier || pid == controlPID else {
                detail += " unverified-occlusion"
                return (false, false)
            }
            if let parent = try attribute(target, kAXParentAttribute, optional: true), CFEqual(parent, button) {
                let role = try menu.role(target)
                detail += " button-child=\(role)"
                return (role == kAXStaticTextRole || role == kAXImageRole, false)
            }
            if try editorSaveChain(target, panel: panel, editor: editor) != nil {
                detail += " different-sheet-control=\(try menu.role(target))"
            } else {
                detail += " unverified-target"
            }
            return (false, false)
        }
        let local = try hit(application, label: "application")
        let global = try hit(AXUIElementCreateSystemWide(), label: "system")
        print("STEP_START name=\(step) \(detail)")
        if returningFromGo, unavailable == 2, roles.first == kAXPopUpButtonRole {
            throw PendingLocationHit.unavailable
        }
        guard global.button && (local.button || local.ancestor) else {
            throw RunnerError.desktopBlocked("\(step) expected=verified-button actual=unverified")
        }
    }

    func enterFromSettings(_ entry: SettingsEntry, button: AXUIElement, settings: AXUIElement) throws {
        try pressSettingsEntry(entry, button: button, settings: settings, expecting: "Quick Actions")
        let step = entry.step
        var waiting: AXUIElement?
        let state = entry == .region ? "waiting" : "overlay"
        overlay = try menu.wait("\(step)-\(state)", expected: "single focused full-screen panel", seconds: 8) { actual in
            let previous = waiting
            waiting = nil
            let windows = try self.captureWindows()
            actual = "windows=\(windows.count)"
            guard windows.count == 1, let panel = windows.first, !CFEqual(panel, settings),
                  try self.focusedOverlay(panel) else { return nil }
            if entry == .fullScreen { return panel }
            for id in ["selection.width", "selection.height", "selection.fixed", "output.saveAs", "output.copy"] {
                if try self.find(id, in: panel) != nil {
                    throw RunnerError.assertionFailed("settings-region-waiting expected=no-selection actual=\(id)")
                }
            }
            // Require a second observation of the same panel before sending Esc.
            if let previous, CFEqual(previous, panel) { return panel }
            waiting = panel
            return nil
        }
    }

    func dragAndCheckSettingsSelection() throws {
        try dragSettingsSelection(from: selection.origin, to: CGPoint(x: selection.maxX, y: selection.maxY))
        _ = try waitForSelection()
    }

    var displaySize: CGSize { screen.frame.size }

    func expectScreenSelection(_ size: CGSize, step: String) throws {
        selection = CGRect(origin: .zero, size: size)
        // AX may report a full-screen panel while its WindowServer frame is animating.
        let center = CGPoint(x: screen.frame.midX, y: screen.frame.midY)
        let windowNumber = try stableSettingsOverlay(at: center, step: step)
        let panels = try windows()
        guard let overlay, panels.count == 1, CFEqual(panels[0], overlay),
              try find("selection.fixed", in: overlay) == nil else {
            throw RunnerError.assertionFailed("\(step) expected=single-adjustable-overlay actual=windows:\(panels.count)")
        }

        // AX uses a top-left origin. Keep the controls clear of both the menu bar and Dock.
        var visible = screen.visibleFrame
        visible.origin.y = screen.frame.maxY - visible.maxY
        let system = AXUIElementCreateSystemWide()
        var previous: SelectionFrames?
        let frames: SelectionFrames = try menu.wait("\(step)-controls", expected: "stable dimensions and exact center hits") { actual in
            let prior = previous
            previous = nil
            actual = "visible=\(visible)"
            let current = try self.windows()
            guard current.count == 1, CFEqual(current[0], overlay), try self.focusedOverlay(overlay),
                  try self.find("selection.fixed", in: overlay) == nil else { return nil }
            guard try self.settingsOverlay(at: center) == windowNumber else {
                throw RunnerError.assertionFailed("\(step) expected=stable-overlay actual=target-changed")
            }
            @MainActor func checkedFrame(_ id: String) throws -> CGRect? {
                guard let control = try self.find(id, in: overlay), try self.owned(control),
                      let frame = try self.menu.onScreen(control), visible.contains(frame),
                      let owner = try self.attribute(control, kAXTopLevelUIElementAttribute), CFEqual(owner, overlay),
                      try self.attribute(control, kAXEnabledAttribute) as? Bool == true else { return nil }
                actual += " \(id)=\(frame)"
                if id != "output.saveAs" {
                    guard try self.menu.role(control) == kAXTextFieldRole,
                          let value = try self.attribute(control, kAXValueAttribute) as? String,
                          Int(value) == Int(id == "selection.width" ? size.width : size.height) else { return nil }
                } else if try self.menu.role(control) != kAXButtonRole { return nil }
                // App-scoped hit testing can return AXError.notImplemented for a text field.
                // Require the exact candidate element at the topmost screen position.
                @MainActor func hit(_ scope: AXUIElement, _ label: String) throws -> (AXError, Bool) {
                    var element: AXUIElement?
                    let code = AXUIElementCopyElementAtPosition(scope, Float(frame.midX), Float(frame.midY), &element)
                    try self.checkAccess(code, operation: "settings-control-hit")
                    let same = code == .success && element.map { CFEqual($0, control) } == true
                    actual += " \(label)=\(code.rawValue) same=\(same)"
                    return (code, same)
                }
                let (status, local) = try hit(self.application, "app")
                let (systemStatus, topmost) = try hit(system, "system")
                if (status == .success && !local) || (systemStatus == .success && !topmost) {
                    throw RunnerError.assertionFailed("\(step) expected=exact-center-hit actual=\(actual)")
                }
                guard topmost, local || (id != "output.saveAs" && status == .notImplemented) else { return nil }
                return frame
            }
            guard let width = try checkedFrame("selection.width"), let height = try checkedFrame("selection.height"),
                  let save = try checkedFrame("output.saveAs") else { return nil }
            let observed = SelectionFrames(saveButton: save, widthField: width, heightField: height)
            previous = observed
            return prior == observed ? observed : nil
        }
        print("STEP_PASS name=\(step) size=\(size) controls=\(frames)")
    }

    func dragBottomRightCorner(inwardX: CGFloat, inwardY: CGFloat) throws {
        // The corner handle is reachable from inside the display.
        let start = CGPoint(x: displaySize.width - 2, y: displaySize.height - 2)
        let end = CGPoint(x: start.x - inwardX, y: start.y - inwardY)
        print("STEP_START name=drag-bottom-right from=\(start) to=\(end)")
        try dragSettingsSelection(from: start, to: end)
    }

    // The single display and borderless overlay share Quartz's top-left coordinates.
    // AppKit hit testing uses the bottom-left origin.
    private func settingsOverlay(at point: CGPoint, exact control: AXUIElement? = nil) throws -> Int? {
        let pid = process.processIdentifier
        let system = AXUIElementCreateSystemWide()
        try requireOverlayFocus()
        guard screen.frame.contains(point) else { return nil }
        let location = CGPoint(x: point.x, y: screen.frame.maxY - point.y)
        let number = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0)
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let panels = try windows()
        guard let overlay, panels.count == 1, CFEqual(panels[0], overlay), number > 0,
              let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        let fullScreen = windows.filter { item in
            guard item[kCGWindowOwnerPID as String] as? Int == Int(pid),
                  let frame = item[kCGWindowBounds as String] as? NSDictionary else { return false }
            return CGRect(dictionaryRepresentation: frame) == screen.frame
        }
        guard fullScreen.count == 1, fullScreen[0][kCGWindowNumber as String] as? Int == number else { return nil }
        var hit: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit)
        try checkAccess(result, operation: "settings-overlay-hit")
        // Size clicks must never accept a different control owned by the same process.
        if let control, result == .success || hit != nil, hit.map({ CFEqual($0, control) }) != true {
            throw RunnerError.assertionFailed("size-click expected=exact-center-hit actual=conflicting-system-hit")
        }
        guard result == .success, let hit, try owned(hit) else { return nil }
        return number
    }

    private func stableSettingsOverlay(at point: CGPoint, step: String, exact control: AXUIElement? = nil) throws -> Int {
        try stableOverlayNumber(step: step) { try settingsOverlay(at: point, exact: control) }
    }

    private func stableOverlayNumber(step: String, read: () throws -> Int?) throws -> Int {
        // The AX window can become focused before it receives mouse events.
        var windowNumber: Int?
        var stable = 0
        for _ in 0...30 {
            pumpEvents()
            let current = try read()
            stable = current == nil ? 0 : (current == windowNumber ? stable + 1 : 1)
            windowNumber = current
            if stable == 5 { break }
        }
        guard let windowNumber, stable == 5 else {
            throw RunnerError.desktopBlocked("\(step) expected=stable-full-screen-overlay actual=consecutive:\(stable)")
        }
        print("STEP_PASS name=\(step)-geometry pid=\(process.processIdentifier) window=\(windowNumber) bounds=\(screen.frame) stable=\(stable)")
        return windowNumber
    }

    private func dragSettingsSelection(from start: CGPoint, to end: CGPoint) throws {
        let pid = process.processIdentifier
        let windowNumber = try stableSettingsOverlay(at: start, step: "settings-drag")
        guard NSEvent.pressedMouseButtons == 0,
              let original = CGEvent(source: nil)?.location else {
            throw RunnerError.desktopBlocked("region-drag expected=stable-candidate-overlay-and-pointer actual=unverified")
        }
        func checkTarget(_ point: CGPoint) throws {
            guard try settingsOverlay(at: point) == windowNumber else {
                throw RunnerError.desktopBlocked("region-drag expected=same-overlay-at-\(point) actual=target-changed")
            }
        }

        func mouse(_ kind: CGEventType, _ point: CGPoint) throws -> CGEvent {
            guard let event = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: point,
                                      mouseButton: .left) else {
                throw RunnerError.assertionFailed("region-input expected=mouse-event actual=creation-failed")
            }
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            return event
        }

        func performDrag() throws {
            pumpEvents()
            try checkTarget(start)
            guard NSEvent.pressedMouseButtons == 0 else {
                throw RunnerError.desktopBlocked("region-drag expected=no-buttons-down actual=pointer-in-use")
            }
            var up = try mouse(.leftMouseUp, start)
            try mouse(.leftMouseDown, start).post(tap: .cghidEventTap)
            // Release even if the candidate exits or loses focus mid-gesture.
            defer {
                up.timestamp = DispatchTime.now().uptimeNanoseconds
                up.post(tap: .cghidEventTap)
                pumpEvents()
            }
            for step in 1...4 {
                pumpEvents()
                let fraction = CGFloat(step) / 4
                let point = CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
                try checkTarget(point)
                let dragged = try mouse(.leftMouseDragged, point)
                up = try mouse(.leftMouseUp, point)
                dragged.post(tap: .cghidEventTap)
            }
            pumpEvents()
            try checkTarget(end)
        }

        try checkTarget(start)
        print("STEP_START name=region-drag pid=\(pid) window=\(windowNumber) from=\(start) to=\(end)")
        try mouse(.mouseMoved, start).post(tap: .cghidEventTap)
        do {
            try performDrag()
        } catch {
            if CGWarpMouseCursorPosition(original) != .success { fputs("CLEANUP_FAILED region-pointer\n", stderr) }
            throw error
        }
        guard CGWarpMouseCursorPosition(original) == .success else {
            throw RunnerError.assertionFailed("CLEANUP_FAILED region-pointer")
        }
        draggedOverlayNumber = windowNumber
    }

    func prepareGrid(round: Int) throws -> [RegionCopyFixture.RGB] {
        guard let grid = window.contentView as? ColorGrid else {
            throw RunnerError.assertionFailed("missing color grid")
        }
        let colors = grid.prepare(round: round, selection: selection)
        window.display()
        try expectClosed()
        return colors
    }

    func enterRegion(round: Int) throws -> [RegionCopyFixture.RGB] {
        let colors = try prepareGrid(round: round)
        let item = try menu.statusItem(expected: "Finepin")
        try menu.open(item)
        let capture = try menu.visibleEntry(in: item, title: "Capture Region")
        try requireSession()
        guard fixtureFocused else {
            throw RunnerError.desktopBlocked("expected=focused-synthetic-fixture actual=focus-lost")
        }
        print("STEP_START name=enter-region round=\(round)")
        let result = AXUIElementPerformAction(capture, kAXPressAction as CFString)
        try checkAccess(result, operation: "capture-region-AXPress")
        guard result == .success || result == .cannotComplete else {
            throw RunnerError.assertionFailed("capture-region expected=AXPress actual=\(result.rawValue)")
        }
        overlay = try menu.wait("region-overlay", expected: "focused-full-screen-panel", seconds: 8) { actual in
            let windows = try self.windows()
            actual = "windows=\(windows.count)"
            guard windows.count == 1, let candidate = windows.first else { return nil }
            if try self.containsPermissionAlert(candidate, depth: 3) {
                throw RunnerError.desktopBlocked("expected=Finepin-Screen-Recording actual=permission-alert")
            }
            guard try self.focusedOverlay(candidate), try self.saveButton(in: candidate) == nil else { return nil }
            return candidate
        }
        return colors
    }

    func select(round: Int, rect: CGRect? = nil) throws -> [RegionCopyFixture.RGB] {
        if let rect { selection = rect }
        let colors = try enterRegion(round: round)
        let start = selection.origin
        let end = CGPoint(x: selection.maxX, y: selection.maxY)
        try drag(from: start, to: end)
        selectionFrames = try waitForSelection()
        return colors
    }

    func adjustSelection(from start: CGPoint, to end: CGPoint, expectedCrop: CGRect) throws {
        guard let before = selectionFrames, try waitForSelection() == before else {
            throw RunnerError.assertionFailed("adjust-selection expected=stable-selection actual=changed")
        }
        let expected = expectedCrop.offsetBy(dx: floor(screen.frame.midX), dy: floor(screen.frame.midY))
        // Here the size fields sit above the top-left corner, clear of screen edges.
        // A move preserves both values, so wait for the field itself to move.
        let target = before.widthField.offsetBy(dx: expected.minX - selection.minX, dy: expected.minY - selection.minY)
        try drag(from: start, to: end)
        selection = expected
        let adjusted: SelectionFrames = try menu.wait("adjusted-width-position", expected: "\(target)") { actual in
            let frames = try self.waitForSelection()
            actual = "\(frames.widthField)"
            return frames.widthField == target ? frames : nil
        }
        selectionFrames = adjusted
    }

    func pressFWhileWaiting() throws {
        guard let overlay else {
            throw RunnerError.assertionFailed("before-F expected=waiting-for-selection actual=missing-overlay")
        }
        for id in ["selection.width", "selection.height", "selection.fixed", "output.saveAs", "output.copy"] {
            if try find(id, in: overlay) != nil {
                throw RunnerError.assertionFailed("before-F expected=no-selection actual=\(id)")
            }
        }
        try sendKey(3) // Plain F.
    }

    func dragAndCheckSelection(from start: CGPoint, to end: CGPoint, expected: CGRect,
                               pinSize: CGSize, step: String) throws {
        guard pinSize.width == pinSize.height, pinSize.width == 32 || pinSize.width == 34 else {
            throw RunnerError.assertionFailed("\(step) expected=32-or-34-pt-square-AX-pin actual=\(pinSize)")
        }
        print("STEP_START name=\(step) from=\(start) to=\(end) expected=\(expected)")
        let resizing = selection.size != expected.size
        try drag(from: start, to: end)
        selection = expected
        if resizing { _ = try waitForSelection(step: step + "-dimensions") }

        // The 32 pt pin sits 8 pt to the right. AX can expand its frame by 1 pt
        // per side. Keep the exact center and the same AX size observed after F.
        // While the selection touches the top edge the pin clears the menu bar.
        let pinTop = max(expected.minY, screen.frame.maxY - screen.visibleFrame.maxY)
        let pin = CGRect(x: expected.maxX + 24 - pinSize.width / 2, y: pinTop + 16 - pinSize.height / 2,
                         width: pinSize.width, height: pinSize.height)
        try rightEdgePin(matching: pin)
        // A move preserves both dimensions. Read fresh frames only after the pin moved.
        selectionFrames = try waitForSelection(step: step + "-settled")
    }

    func restoreSelection(matching expected: SelectionFrames) throws {
        guard let overlay, try saveButton(in: overlay) == nil else {
            throw RunnerError.assertionFailed("before-R expected=waiting-for-selection actual=missing-overlay-or-already-selected")
        }
        try sendKey(15) // Plain R, without dragging a new rectangle.
        let restored = try waitForSelection()
        guard restored == expected else {
            throw RunnerError.assertionFailed("restore-B expected=\(expected) actual=\(restored)")
        }
        selectionFrames = restored
        print("STEP_PASS name=restore-B frames=\(restored)")
    }

    func openSavePanel() throws -> AXUIElement {
        guard let selectionFrames, try waitForSelection() == selectionFrames else {
            throw RunnerError.assertionFailed("save-as expected=stable-selection-controls actual=moved-or-missing")
        }
        try sendKey(1, flags: .maskCommand)
        return try waitForSavePanel()
    }

    private func waitForSavePanel() throws -> AXUIElement {
        return try menu.wait("save-as", expected: "focused Save As sheet with Finepin filename") { actual in
            guard let overlay = self.overlay, let panel = try self.sheet(in: overlay) else { return nil }
            actual = "sheet-without-matching-focus"
            guard let field = try self.focusedField(in: panel) else { return nil }
            guard let name = try self.attribute(field, kAXValueAttribute, optional: true) as? String else {
                throw RunnerError.desktopBlocked("save-as expected=readable-filename actual=not-exposed")
            }
            actual = "unexpected-filename"
            guard name.wholeMatch(of: /^Finepin-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}(\.png)?$/) != nil else { return nil }
            actual = "focused sheet with Finepin filename"
            return panel
        }
    }

    func cancelSavePanel(_ panel: AXUIElement, name: String? = nil) throws {
        // A cancelled write must be observable in the directory under test.
        let destination = RegionSaveDestination(self, panel)
        let (field, filename) = try destination.chooseDirectoryAndVerify(name: name)
        try cancelSavePanel(panel, field: field, filename: filename)
    }

    func sendSavePanelKey(_ key: CGKeyCode, flags: CGEventFlags = [], panel: AXUIElement,
                          field: AXUIElement, filename: String) throws {
        let destination = RegionSaveDestination(self, panel)
        try sendKey(key, flags: flags) {
            do {
                try destination.verifyDestination(field: field, filename: filename)
            } catch {
                throw destination.panelError(error)
            }
        }
    }

    func cancelSavePanel(_ panel: AXUIElement, field: AXUIElement, filename: String) throws {
        try sendSavePanelKey(53, panel: panel, field: field, filename: filename)
        let restored = try waitForSelection()
        guard restored == selectionFrames else {
            throw RunnerError.assertionFailed("restore-selection expected=\(String(describing: selectionFrames)) actual=\(restored)")
        }
        print("STEP_PASS name=restore-selection frames=\(restored)")
    }

    func cancelGuardedPanel(_ panel: AXUIElement) throws {
        guard guardedSavePanel, let original = overlay, let frames = selectionFrames else {
            throw RunnerError.desktopBlocked("save-cancel expected=original-overlay actual=missing")
        }
        try RegionSaveDestination(self, panel).cancelInPrivateDirectory()
        try menu.wait("save-cancel-return", expected: "same focused overlay without sheet") { actual -> Void? in
            let windows = try self.windows()
            let same = windows.count == 1 && CFEqual(windows[0], original)
            actual = "windows=\(windows.count) sameOverlay=\(same)"
            guard same else { return nil }
            if let attached = try self.sheet(in: original) {
                actual += " sameSheet=\(CFEqual(attached, panel))"
                guard CFEqual(attached, panel) else {
                    throw RunnerError.assertionFailed("save-cancel expected=original-sheet-or-none actual=\(actual)")
                }
                return nil
            }
            let focused = try self.focusedOverlay(original)
            actual += " sheet=false overlayFocused=\(focused)"
            return focused ? () : nil
        }
        try verifyOutputDirectory()
        let restored = try waitForSelection()
        guard restored == frames, restored == selectionFrames else {
            throw RunnerError.assertionFailed("restore-selection expected=\(String(describing: selectionFrames)) actual=\(restored)")
        }
        print("STEP_PASS name=restore-selection frames=\(restored)")
    }

    func escapeOverlay() throws {
        try sendKey(53)
    }

    func selectForReturnCopy(round: Int, rect: CGRect) throws -> [RegionCopyFixture.RGB] {
        guard let grid = window.contentView as? ColorGrid else {
            throw RunnerError.assertionFailed("return-selection expected=color-grid actual=missing")
        }
        // The crop marker and bottom-right quadrant share a fresh color for this capture.
        grid.returnCopyMarker = .init(red: .random(in: 64...191), green: .random(in: 0...255),
                                      blue: .random(in: 0...255))
        defer { grid.returnCopyMarker = nil }
        return try select(round: round, rect: rect)
    }

    func pressReturnOnCanvas(checkClipboard: () throws -> Void) throws {
        guard let selectionFrames, try waitForSelection() == selectionFrames, let overlay else {
            throw RunnerError.assertionFailed("return-selection expected=stable-selection actual=changed")
        }
        guard try canvasHasFocus(in: overlay, step: "return-focus") else {
            throw RunnerError.desktopBlocked("return-focus expected=focused-canvas actual=unexpected-control")
        }
        try checkClipboard()
        try sendKey(36)
    }

    private func canvasHasFocus(in overlay: AXUIElement, step: String) throws -> Bool {
        // The unannotated canvas is an NSView. AppKit can expose its enclosing
        // window as the focused AX element.
        guard let value = try attribute(application, kAXFocusedUIElementAttribute, optional: true),
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            throw RunnerError.desktopBlocked("\(step) expected=focused-canvas actual=not-exposed")
        }
        let focused = value as! AXUIElement
        if CFEqual(focused, overlay) { return true }
        guard try owned(focused), try menu.role(focused) == kAXGroupRole,
              try menu.onScreen(focused) == screen.frame,
              let owner = try attribute(focused, kAXTopLevelUIElementAttribute, optional: true) else { return false }
        return CFEqual(owner, overlay)
    }

    func expectClosed() throws {
        try menu.wait("region-closed", expected: "no-candidate-windows,fixture-focused") { actual -> Void? in
            self.pumpEvents()
            let windows = try self.windows()
            actual = "windows=\(windows.count) fixtureFocused=\(self.fixtureFocused)"
            guard windows.isEmpty, self.fixtureFocused else { return nil }
            return ()
        }
        overlay = nil
        editorSheet = nil
        clickedOverlayNumber = nil
        draggedOverlayNumber = nil
        selectionFrames = nil
    }

    func attribute(_ element: AXUIElement, _ name: String, optional: Bool = false) throws -> CFTypeRef? {
        try menu.attribute(element, name, optional: optional)
    }

    @discardableResult
    func requirePanelFocus(_ panel: AXUIElement) throws -> AXUIElement {
        try requireSession()
        guard let owner = try saveOwner(of: panel), let current = try sheet(in: owner), CFEqual(current, panel),
              let field = try focusedField(in: panel), editorSheet.map({ CFEqual($0.field, field) }) ?? true else {
            throw RunnerError.assertionFailed("save-panel expected=focused-candidate-sheet actual=focus-lost")
        }
        return field
    }

    func checkAccess(_ result: AXError, operation: String) throws {
        try menu.checkAccess(result, operation: operation)
    }

    private func requireSession() throws {
        try StatusItemMenuE2E.requireDesktop()
        guard CGPreflightPostEventAccess(), NSScreen.screens == [screen], window.frame == screen.frame,
              window.isVisible, window.isOnActiveSpace else {
            throw RunnerError.desktopBlocked("expected=isolated-display-and-input actual=unavailable")
        }
        guard process.isRunning else {
            throw RunnerError.assertionFailed("region-candidate expected=running actual=exited")
        }
    }

    private var fixtureFocused: Bool {
        NSApp.isActive && window.isKeyWindow && window.isVisible && window.isOnActiveSpace
            && window.occlusionState.contains(.visible)
            && NSWindow.windowNumber(at: NSPoint(x: screen.frame.midX, y: screen.frame.midY),
                                     belowWindowWithWindowNumber: 0) == window.windowNumber
    }

    private func pumpEvents() {
        let until = Date().addingTimeInterval(0.025)
        while let event = NSApp.nextEvent(matching: .any, until: until, inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
        NSApp.updateWindows()
    }

    private func windows() throws -> [AXUIElement] {
        guard let windows = try attribute(application, kAXWindowsAttribute) as? [AXUIElement] else {
            throw RunnerError.assertionFailed("candidate expected=AXWindows actual=invalid")
        }
        return windows
    }

    private func owned(_ node: AXUIElement) throws -> Bool {
        var pid: pid_t = 0
        let result = AXUIElementGetPid(node, &pid)
        try checkAccess(result, operation: "region-AXUIElementGetPid")
        return result == .success && pid == process.processIdentifier
    }

    // The region panel is nonactivating. Its key window can belong to Finepin
    // while the fixture remains the active application.
    private func focusedOverlay(_ node: AXUIElement) throws -> Bool {
        guard try owned(node), try menu.role(node) == kAXWindowRole,
              try menu.onScreen(node) == screen.frame,
              let focused = try attribute(application, kAXFocusedWindowAttribute),
              CFEqual(focused, node), try sheet(in: node) == nil else { return false }
        return true
    }

    private func sheet(in node: AXUIElement) throws -> AXUIElement? {
        let sheets = try menu.children(node).filter { try menu.role($0) == kAXSheetRole }
        guard sheets.count <= 1 else {
            throw RunnerError.assertionFailed("save-as expected=single-sheet actual=multiple")
        }
        return sheets.first
    }

    private func focusedField(in panel: AXUIElement) throws -> AXUIElement? {
        guard try owned(panel), try menu.onScreen(panel) != nil,
              try attribute(application, kAXFrontmostAttribute) as? Bool == true,
              let window = try attribute(application, kAXFocusedWindowAttribute),
              CFEqual(window, panel) else { return nil }
        guard let focused = try attribute(application, kAXFocusedUIElementAttribute, optional: true),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            throw RunnerError.desktopBlocked("save-as expected=focused-control actual=not-exposed")
        }
        let field = focused as! AXUIElement
        if guardedSavePanel {
            guard try saveControl(field, belongsTo: panel, in: panel) else {
                throw RunnerError.desktopBlocked("save-as expected=verified-control-owner actual=unverified")
            }
            guard try menu.role(field) == kAXTextFieldRole,
                  try attribute(field, kAXEnabledAttribute) as? Bool == true else { return nil }
            return field
        }
        guard let owner = try attribute(field, kAXTopLevelUIElementAttribute, optional: true),
              let role = try attribute(field, kAXRoleAttribute, optional: true) as? String else {
            throw RunnerError.desktopBlocked("save-as expected=control-ownership actual=not-exposed")
        }
        guard CFEqual(owner, panel), role == kAXTextFieldRole,
              try attribute(field, kAXEnabledAttribute) as? Bool == true else { return nil }
        return field
    }

    private func saveOwner(of panel: AXUIElement) throws -> AXUIElement? {
        guard let binding = editorSheet else { return overlay }
        guard guardedSavePanel, CFEqual(binding.panel, panel), try owned(binding.editor),
              let parent = try attribute(panel, kAXParentAttribute), CFEqual(parent, binding.editor) else {
            throw RunnerError.desktopBlocked("editor-save-sheet expected=original-editor-and-sheet actual=changed")
        }
        return binding.editor
    }

    func checkOriginalEditorFilename(_ field: AXUIElement, name: String) throws {
        if let binding = editorSheet, !CFEqual(binding.field, field) || name != binding.name {
            throw RunnerError.desktopBlocked("editor-save-sheet expected=original-filename actual=changed")
        }
    }

    // Require the exact focused panel and its owner before using the same
    // local-ancestor/system-control hit rule as the editor's remote panel.
    func verifyRegionHit(_ control: AXUIElement, panel: AXUIElement, returningFromGo: Bool = false) throws {
        guard let owner = try saveOwner(of: panel), try saveControl(control, belongsTo: panel, in: panel) else {
            throw RunnerError.desktopBlocked("region-panel-hit expected=verified-owner actual=unverified")
        }
        try verifyEditorCancelHit(control, panel: panel, editor: owner, step: "region-panel-hit",
                                  returningFromGo: returningFromGo)
    }

    // Remote controls can omit AXTopLevelUIElement and AXWindow. Follow AXParent
    // to the exact focused sheet, rejecting any conflicting owner along the way.
    func saveControl(_ control: AXUIElement, belongsTo target: AXUIElement, in panel: AXUIElement,
                     under prompt: AXUIElement? = nil) throws -> Bool {
        guard let owner = try saveOwner(of: panel), try owned(owner), try owned(panel),
              let attached = try sheet(in: owner), CFEqual(attached, panel),
              try attribute(application, kAXFrontmostAttribute) as? Bool == true,
              let focused = try attribute(application, kAXFocusedWindowAttribute), CFEqual(focused, prompt ?? target) else {
            return false
        }
        if let prompt {
            guard CFEqual(target, panel), let child = try sheet(in: panel), CFEqual(child, prompt),
                  let parent = try attribute(prompt, kAXParentAttribute), CFEqual(parent, panel) else { return false }
        }
        if !CFEqual(target, panel) {
            guard let child = try sheet(in: panel), CFEqual(child, target),
                  let parent = try attribute(target, kAXParentAttribute, optional: true),
                  CFEqual(parent, panel) else { return false }
        }

        var node = control
        var seen: [AXUIElement] = []
        // Match the maximum container depth of RegionSaveDestination.visibleControls.
        for _ in 0...6 {
            if let top = try attribute(node, kAXTopLevelUIElementAttribute, optional: true),
               !CFEqual(top, target) { return false }
            if let window = try attribute(node, kAXWindowAttribute, optional: true),
               !CFEqual(window, owner) { return false }
            guard let value = try attribute(node, kAXParentAttribute, optional: true),
                  CFGetTypeID(value) == AXUIElementGetTypeID() else { return false }
            let parent = value as! AXUIElement
            if CFEqual(parent, target) { return true }
            seen.append(node)
            guard !seen.contains(where: { CFEqual($0, parent) }),
                  try [kAXGroupRole, kAXSplitGroupRole, kAXToolbarRole].contains(menu.role(parent)) else { return false }
            node = parent
        }
        return false
    }

    private func containsPermissionAlert(_ node: AXUIElement, depth: Int) throws -> Bool {
        if try menu.role(node) == kAXStaticTextRole,
           try attribute(node, kAXValueAttribute) as? String == "Screen Recording Permission Required" { return true }
        guard depth > 0 else { return false }
        return try menu.children(node, allowLeaf: true).contains { try containsPermissionAlert($0, depth: depth - 1) }
    }

    private func find(_ id: String, in node: AXUIElement, depth: Int = 6) throws -> AXUIElement? {
        if try attribute(node, kAXIdentifierAttribute, optional: true) as? String == id { return node }
        guard depth > 0 else { return nil }
        for child in try menu.children(node, allowLeaf: true) {
            if let found = try find(id, in: child, depth: depth - 1) { return found }
        }
        return nil
    }

    private func saveButton(in node: AXUIElement) throws -> AXUIElement? {
        try find("output.saveAs", in: node)
    }

    private func waitForSelection(step: String = "region-selected") throws -> SelectionFrames {
        let size = "\(Int(selection.width))x\(Int(selection.height))"
        return try menu.wait(step, expected: "\(size) points and enabled Save as") { actual in
            guard let overlay = self.overlay, try self.focusedOverlay(overlay),
                  let button = try self.saveButton(in: overlay), try self.owned(button),
                  try self.menu.role(button) == kAXButtonRole,
                  try self.attribute(button, kAXEnabledAttribute) as? Bool == true,
                  let frame = try self.menu.onScreen(button),
                  try self.menu.centerHits(button, frame: frame, actual: &actual) else { return nil }

            // The toolbar can clamp to a screen edge even when the selection moves.
            @MainActor func fieldFrame(_ id: String, length: CGFloat) throws -> CGRect? {
                guard let field = try self.find(id, in: overlay), try self.owned(field),
                      try self.menu.role(field) == kAXTextFieldRole,
                      let owner = try self.attribute(field, kAXTopLevelUIElementAttribute), CFEqual(owner, overlay),
                      let text = try self.attribute(field, kAXValueAttribute) as? String,
                      let bounds = try self.menu.onScreen(field) else {
                    actual += " \(id)=unverified"
                    return nil
                }
                actual += " \(id)=\(text) frame=\(bounds)"
                return Int(text) == Int(length) ? bounds : nil
            }
            guard let width = try fieldFrame("selection.width", length: self.selection.width),
                  let height = try fieldFrame("selection.height", length: self.selection.height) else { return nil }
            return SelectionFrames(saveButton: frame, widthField: width, heightField: height)
        }
    }

    private func requireOverlayFocus() throws {
        try requireSession()
        guard let overlay, try focusedOverlay(overlay) else {
            throw RunnerError.assertionFailed("region-input expected=focused-overlay actual=focus-lost")
        }
    }

    private func sendKey(_ key: CGKeyCode, flags: CGEventFlags = [],
                         verifyPanel: (() throws -> Void)? = nil) throws {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else {
            throw RunnerError.assertionFailed("region-input expected=key-pair actual=creation-failed")
        }
        if let verifyPanel { try verifyPanel() } else { try requireOverlayFocus() }
        for event in [down, up] {
            event.flags = flags
            event.postToPid(process.processIdentifier)
        }
        print("STEP_START name=region-key key=\(key) target=\(verifyPanel == nil ? "overlay" : "sheet")")
    }

    private func drag(from start: CGPoint, to end: CGPoint) throws {
        if guardedSavePanel {
            try dragSettingsSelection(from: start, to: end)
            return
        }
        func mouse(_ kind: CGEventType, _ point: CGPoint) throws -> CGEvent {
            guard let event = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: point,
                                      mouseButton: .left) else {
                throw RunnerError.assertionFailed("region-input expected=mouse-event actual=creation-failed")
            }
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            return event
        }
        let up = try mouse(.leftMouseUp, end)
        try requireOverlayFocus()
        try mouse(.mouseMoved, start).postToPid(process.processIdentifier)
        try mouse(.leftMouseDown, start).postToPid(process.processIdentifier)
        defer { if process.isRunning { up.postToPid(process.processIdentifier) } }
        for step in 1...4 {
            pumpEvents()
            try requireOverlayFocus()
            let fraction = CGFloat(step) / 4
            let point = CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
            try mouse(.leftMouseDragged, point).postToPid(process.processIdentifier)
        }
    }
}

private final class FixtureWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

private final class ColorGrid: NSView {
    override var isFlipped: Bool { true }
    private var colors: [RegionCopyFixture.RGB] = []
    private var center = CGPoint.zero
    private var showCropMarker = false
    var returnCopyMarker: RegionCopyFixture.RGB?

    func prepare(round: Int, selection: CGRect) -> [RegionCopyFixture.RGB] {
        colors = [.init(red: 220, green: 38, blue: 38), .init(red: 23, green: 182, blue: 77),
                  .init(red: 23, green: 85, blue: 212), .init(red: 238, green: 191, blue: 27)]
        // Distinguish the restoration frame from both earlier captures.
        if round == 3 {
            colors.swapAt(0, 1)
            colors.swapAt(2, 3)
        }
        if round.isMultiple(of: 2) { colors.reverse() }
        if let returnCopyMarker { colors[3] = returnCopyMarker }
        center = CGPoint(x: floor(bounds.midX), y: floor(bounds.midY))
        showCropMarker = selection.midX != center.x || selection.midY != center.y
        needsDisplay = true
        return colors
    }

    override func draw(_ dirtyRect: NSRect) {
        for (index, color) in colors.enumerated() {
            let x = index.isMultiple(of: 2) ? 0 : center.x
            let y = index < 2 ? 0 : center.y
            color.color.setFill()
            CGRect(x: x, y: y, width: x == 0 ? center.x : bounds.width - x,
                   height: y == 0 ? center.y : bounds.height - y).fill()
        }
        // A crop scaled around the grid intersection can preserve both dividing lines.
        if showCropMarker, let color = colors.last {
            color.color.setFill()
            CGRect(x: center.x - 53, y: center.y - 29, width: 13, height: 9).fill()
        }
    }
}

extension RegionCaptureFixture {
    // The toolbar may clamp to the screen, but this centered crop always has
    // room for the pin immediately to the right of the selection.
    @discardableResult
    func rightEdgePin(matching expected: CGRect? = nil) throws -> CGRect {
        try menu.wait("width-right-edge", expected: expected.map { "\($0)" } ?? "visible-pin") { actual in
            try self.requireOverlayFocus()
            guard let overlay = self.overlay, let pin = try self.find("pin.create", in: overlay),
                  try self.owned(pin), try self.menu.role(pin) == kAXButtonRole,
                  let frame = try self.menu.onScreen(pin),
                  try self.menu.centerHits(pin, frame: frame, actual: &actual) else { return nil }
            actual = "\(frame)"
            if let expected, frame != expected { return nil }
            return frame
        }
    }

    // A field can lack app-scoped AX hit testing. An actual mismatch from either
    // scope must fail immediately, even if the next observation would match.
    private func controlCenterHits(_ control: AXUIElement, frame: CGRect, isField: Bool,
                                   step: String, actual: inout String) throws -> Bool {
        func hit(_ scope: AXUIElement, _ label: String) throws -> AXError {
            var element: AXUIElement?
            let code = AXUIElementCopyElementAtPosition(scope, Float(frame.midX), Float(frame.midY), &element)
            try checkAccess(code, operation: "\(step)-\(label)-hit")
            let same = element.map { CFEqual($0, control) } == true
            actual += " \(label)=\(code.rawValue) same=\(same)"
            if (code == .success || element != nil) && !same {
                throw RunnerError.assertionFailed("\(step) expected=exact-center-hit actual=\(actual)")
            }
            return code
        }
        let local = try hit(application, "app")
        let system = try hit(AXUIElementCreateSystemWide(), "system")
        return system == .success && (local == .success || (isField && local == .notImplemented))
    }

    func clickUnlockedWidth() throws -> AXUIElement {
        guard let frames = selectionFrames, try waitForSelection() == frames, let overlay,
              let lock = try find("selection.lock", in: overlay), try owned(lock),
              try menu.role(lock) == kAXButtonRole, try menu.onScreen(lock) != nil,
              try attribute(lock, kAXEnabledAttribute) as? Bool == true,
              let label = try attribute(lock, kAXDescriptionAttribute, optional: true) as? String
                  ?? attribute(lock, kAXHelpAttribute, optional: true) as? String else {
            throw RunnerError.desktopBlocked("width-lock expected=visible-labeled-control actual=unverified")
        }
        guard label == "Lock aspect ratio" else {
            throw RunnerError.assertionFailed("width-lock expected=unlocked actual=\(label)")
        }
        _ = try aspectLock(locked: false)
        let field = try idleSizeField(.width, frame: frames.widthField, in: overlay)
        try clickSizeControl(field, frame: frames.widthField, name: "click-unlocked-width")
        return field
    }

    enum SizeAxis: String { case width, height }

    private func idleSizeField(_ axis: SizeAxis, frame: CGRect, in overlay: AXUIElement) throws -> AXUIElement {
        var actual = "frame=\(frame)"
        guard let field = try find("selection.\(axis.rawValue)", in: overlay), try owned(field),
              try menu.role(field) == kAXTextFieldRole,
              let owner = try attribute(field, kAXTopLevelUIElementAttribute), CFEqual(owner, overlay),
              try menu.onScreen(field) == frame, try attribute(field, kAXEnabledAttribute) as? Bool == true,
              try attribute(field, kAXFocusedAttribute) as? Bool == false,
              try controlCenterHits(field, frame: frame, isField: true, step: "\(axis)-click", actual: &actual) else {
            throw RunnerError.assertionFailed("\(axis)-click expected=enabled-field-at-center actual=\(actual)")
        }
        print("STEP_PASS name=idle-\(axis) \(actual)")
        return field
    }

    private func clickSizeControl(_ control: AXUIElement, frame: CGRect, name: String, isLock: Bool = false) throws {
        let point = CGPoint(x: frame.midX, y: frame.midY)
        let number = try stableSettingsOverlay(at: point, step: name, exact: control)
        func ready() throws -> Bool {
            guard try self.owned(control), let overlay = self.overlay,
                  let owner = try self.attribute(control, kAXTopLevelUIElementAttribute), CFEqual(owner, overlay),
                  try self.menu.onScreen(control) == frame,
                  try self.attribute(control, kAXEnabledAttribute) as? Bool == true else { return false }
            if isLock {
                guard try self.menu.role(control) == kAXButtonRole else { return false }
                let label = try self.attribute(control, kAXDescriptionAttribute, optional: true) as? String
                    ?? self.attribute(control, kAXHelpAttribute, optional: true) as? String
                guard label == "Lock aspect ratio" else { return false }
            } else {
                guard try self.menu.role(control) == kAXTextFieldRole,
                      try self.attribute(control, kAXFocusedAttribute) as? Bool == false else { return false }
            }
            var actual = "frame=\(frame)"
            return try self.controlCenterHits(control, frame: frame, isField: !isLock, step: name, actual: &actual)
                && self.settingsOverlay(at: point, exact: control) == number && NSEvent.pressedMouseButtons == 0
        }

        try clickOverlayOnce(at: point, frame: frame, number: number, name: name, ready: ready)
    }

    private func clickOverlayOnce(at point: CGPoint, frame: CGRect, number: Int, name: String,
                                  verifyPointer: Bool = false, ready: () throws -> Bool) throws {
        // Keep the exact target stable as well as its enclosing full-screen panel.
        for _ in 0..<5 {
            pumpEvents()
            guard try ready() else {
                throw RunnerError.desktopBlocked("\(name) expected=stable-idle-control actual=unverified")
            }
        }
        guard let original = CGEvent(source: nil)?.location,
              let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left),
              let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else {
            throw RunnerError.desktopBlocked("\(name) expected=pointer-and-click-events actual=unavailable")
        }
        for event in [move, down, up] {
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
        }
        func restored() -> Bool {
            if verifyPointer { return WindowRecoveryInput.restore(from: point, to: original) }
            return CGWarpMouseCursorPosition(original) == .success
        }
        // Buttons can track until mouse-up. Never query AX between down and up.
        func clickOnce() throws {
            pumpEvents()
            guard try ready(), !verifyPointer || WindowRecoveryInput.idle(at: point) else {
                throw RunnerError.desktopBlocked("\(name) expected=same-idle-control actual=target-changed")
            }
            down.timestamp = DispatchTime.now().uptimeNanoseconds
            down.post(tap: .cghidEventTap)
            defer {
                up.timestamp = DispatchTime.now().uptimeNanoseconds
                up.post(tap: .cghidEventTap)
                pumpEvents()
            }
            pumpEvents()
        }

        print("STEP_START name=\(name) pid=\(process.processIdentifier) window=\(number) frame=\(frame)")
        if verifyPointer && !WindowRecoveryInput.idle(at: original) {
            throw RunnerError.desktopBlocked("window-click input-changed-before-move")
        }
        move.post(tap: .cghidEventTap)
        do {
            try clickOnce()
            try requireOverlayFocus()
        } catch {
            if !restored() {
                if verifyPointer { throw RunnerError.desktopBlocked("CLEANUP_FAILED window-pointer original=\(error)") }
                fputs("CLEANUP_FAILED size-pointer\n", stderr)
            }
            throw error
        }
        guard restored() else {
            if verifyPointer { throw RunnerError.desktopBlocked("CLEANUP_FAILED window-pointer") }
            throw RunnerError.assertionFailed("CLEANUP_FAILED size-pointer")
        }
    }

    func typeWidth200(in field: AXUIElement) throws {
        // The first click selects the whole value. Observe every edit before the next key.
        try pressSizeKey(19, digit: "2", field: field, draft: "224", replacing: true)
        try pressSizeKey(29, digit: "0", field: field, draft: "2")
        try pressSizeKey(29, digit: "0", field: field, draft: "20")
    }

    func typeWidth450(in field: AXUIElement) throws {
        try pressSizeKey(21, digit: "4", field: field, draft: "400", replacing: true)
        try pressSizeKey(23, digit: "5", field: field, draft: "4")
        try pressSizeKey(29, digit: "0", field: field, draft: "45")
    }

    private func pressSizeKey(_ key: CGKeyCode, digit: String? = nil, field: AXUIElement, draft: String,
                              axis: SizeAxis = .width, replacing: Bool = false) throws {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else {
            throw RunnerError.assertionFailed("\(axis)-input expected=key-pair actual=creation-failed")
        }
        let selection = replacing ? " range=0,\(draft.utf16.count)" : ""
        try menu.wait("\(axis)-draft", expected: "focused-\(axis)-\(draft)\(selection)") { actual -> Void? in
            try self.requireOverlayFocus()
            guard let overlay = self.overlay, try self.owned(field),
                  let owner = try self.attribute(field, kAXTopLevelUIElementAttribute), CFEqual(owner, overlay),
                  try self.attribute(field, kAXEnabledAttribute) as? Bool == true,
                  try self.attribute(field, kAXFocusedAttribute) as? Bool == true,
                  let value = try self.attribute(field, kAXValueAttribute) as? String,
                  let focused = try self.attribute(self.application, kAXFocusedUIElementAttribute, optional: true) else {
                actual = "unverified-field"
                return nil
            }
            actual = "\(axis)=\(value) focused=\(CFEqual(focused, field))"
            guard value == draft, CFEqual(focused, field) else { return nil }
            if replacing {
                var range = CFRange()
                guard let raw = try self.attribute(field, kAXSelectedTextRangeAttribute, optional: true),
                      CFGetTypeID(raw) == AXValueGetTypeID(),
                      AXValueGetValue(raw as! AXValue, .cfRange, &range) else {
                    actual += " range=unavailable"
                    return nil
                }
                actual += " range=\(range.location),\(range.length)"
                guard range.location == 0, range.length == draft.utf16.count else { return nil }
            }
            return ()
        }
        for event in [down, up] {
            event.flags = []
            if var unit = digit?.utf16.first {
                event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
            }
        }
        // A Return sent to the canvas can copy. Check the same field in both
        // scopes immediately before posting the key pair to the candidate.
        let system = AXUIElementCreateSystemWide()
        guard let active = try attribute(system, kAXFocusedUIElementAttribute, optional: true),
              CFEqual(active, field), process.isRunning,
              let focused = try attribute(application, kAXFocusedUIElementAttribute, optional: true),
              CFEqual(focused, field) else {
            throw RunnerError.desktopBlocked("\(axis)-key expected=original-focused-field actual=focus-changed")
        }
        for event in [down, up] {
            event.timestamp = DispatchTime.now().uptimeNanoseconds
            event.postToPid(process.processIdentifier)
        }
    }

    func commitWidthWithReturn(in field: AXUIElement, expected: CGSize) throws {
        print("STEP_START name=return-in-width")
        try pressSizeKey(36, field: field, draft: "200")
        try waitForSizeEditEnd(field)
        selection.size = expected
        selectionFrames = try waitForSelection()
    }

    func discardWidthWithEscape(in field: AXUIElement) throws {
        print("STEP_START name=escape-in-width")
        try pressSizeKey(53, field: field, draft: "450")
        try waitForSizeEditEnd(field)
        guard let overlay, try canvasHasFocus(in: overlay, step: "escape-focus") else {
            throw RunnerError.assertionFailed("escape-focus expected=focused-canvas actual=unexpected-control")
        }
        let restored = try waitForSelection()
        guard restored == selectionFrames else {
            throw RunnerError.assertionFailed("escape-selection expected=\(String(describing: selectionFrames)) actual=\(restored)")
        }
        print("STEP_PASS name=escape-in-width focus=canvas frames=\(restored)")
    }

    private func waitForSizeEditEnd(_ field: AXUIElement, axis: SizeAxis = .width) throws {
        // AXValue also exposes drafts. Require the editor to resign before Save As
        // can change focus and commit a draft itself.
        try menu.wait("\(axis)-edit-ended", expected: "\(axis)-unfocused") { actual -> Void? in
            try self.requireOverlayFocus()
            let focused = try self.attribute(field, kAXFocusedAttribute) as? Bool
            actual = "focused=\(String(describing: focused))"
            guard focused == false else { return nil }
            return ()
        }
    }

    func requireExpansionRoom(from initial: CGRect, to size: CGSize) throws {
        var visible = screen.visibleFrame
        visible.origin.y = screen.frame.maxY - visible.maxY
        // Reserve the right-hand pin and its gap in addition to the entire expanded crop.
        let required = CGRect(x: initial.minX, y: initial.maxY - size.height, width: size.width + 40, height: size.height)
        guard visible.contains(required) else {
            throw RunnerError.desktopBlocked("aspect-expansion expected=\(required) actual=visible:\(visible)")
        }
    }

    private func aspectLock(locked: Bool) throws -> (element: AXUIElement, frame: CGRect) {
        let expected = locked ? "Unlock aspect ratio" : "Lock aspect ratio"
        return try menu.wait("aspect-lock", expected: expected) { actual in
            try self.requireOverlayFocus()
            guard let overlay = self.overlay, let lock = try self.find("selection.lock", in: overlay),
                  try self.owned(lock), try self.menu.role(lock) == kAXButtonRole,
                  let owner = try self.attribute(lock, kAXTopLevelUIElementAttribute), CFEqual(owner, overlay),
                  let frame = try self.menu.onScreen(lock),
                  try self.attribute(lock, kAXEnabledAttribute) as? Bool == true,
                  let label = try self.attribute(lock, kAXDescriptionAttribute, optional: true) as? String
                      ?? self.attribute(lock, kAXHelpAttribute, optional: true) as? String else { return nil }
            actual = label
            guard label == expected, try self.controlCenterHits(lock, frame: frame, isField: false,
                                                               step: "aspect-lock", actual: &actual) else { return nil }
            return (lock, frame)
        }
    }

    func clickAspectLock() throws {
        let lock = try aspectLock(locked: false)
        try clickSizeControl(lock.element, frame: lock.frame, name: "click-aspect-lock", isLock: true)
        guard try aspectLock(locked: true).frame == lock.frame, try waitForSelection() == selectionFrames else {
            throw RunnerError.assertionFailed("aspect-lock expected=unchanged-controls actual=moved")
        }
    }

    func submitSize(_ axis: SizeAxis, value: Int, locked: Bool, expected: CGSize) throws {
        guard let frames = selectionFrames, try waitForSelection() == frames, let overlay else {
            throw RunnerError.assertionFailed("edit-\(axis) expected=stable-selection actual=changed")
        }
        _ = try aspectLock(locked: locked)
        let frame = axis == .width ? frames.widthField : frames.heightField
        let field = try idleSizeField(axis, frame: frame, in: overlay)
        try clickSizeControl(field, frame: frame, name: "click-\(locked ? "locked" : "unlocked")-\(axis)")
        let initial = String(Int(axis == .width ? selection.width : selection.height))
        let keys: [CGKeyCode] = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]
        var draft = ""
        for character in String(value) {
            guard let digit = character.wholeNumberValue else {
                throw RunnerError.assertionFailed("edit-\(axis) expected=decimal-digit actual=\(character)")
            }
            try pressSizeKey(keys[digit], digit: String(character), field: field,
                             draft: draft.isEmpty ? initial : draft, axis: axis, replacing: draft.isEmpty)
            draft.append(character)
        }
        print("STEP_START name=return-in-\(axis) value=\(value) locked=\(locked)")
        try pressSizeKey(36, field: field, draft: draft, axis: axis)
        try waitForSizeEditEnd(field, axis: axis)
        guard try canvasHasFocus(in: overlay, step: "return-focus") else {
            throw RunnerError.assertionFailed("return-focus expected=focused-canvas actual=unexpected-control")
        }
        selection = CGRect(x: selection.minX, y: selection.maxY - expected.height,
                           width: expected.width, height: expected.height)
        let committed = try waitForSelection(step: "committed-\(axis)")
        _ = try idleSizeField(.width, frame: committed.widthField, in: overlay)
        _ = try idleSizeField(.height, frame: committed.heightField, in: overlay)
        _ = try aspectLock(locked: locked)
        selectionFrames = committed
    }
}

extension RegionCaptureFixture {
    // The AX application and physical hit must agree before requesting
    // metadata for exactly one WindowServer ID. Never enumerate the desktop.
    private func windowOverlay(at point: CGPoint, exact control: AXUIElement? = nil) throws -> Int? {
        try requireOverlayFocus()
        let panels = try windows()
        guard let overlay, panels.count == 1, CFEqual(panels[0], overlay),
              screen.frame.contains(point) else { return nil }
        let location = CGPoint(x: point.x, y: screen.frame.maxY - point.y)
        let number = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0)
        guard number > 0, let id = CGWindowID(exactly: number),
              clickedOverlayNumber == nil || clickedOverlayNumber == number else { return nil }

        var hit: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
        try checkAccess(result, operation: "window-overlay-hit")
        if let control, result == .success || hit != nil, hit.map({ CFEqual($0, control) }) != true {
            throw RunnerError.assertionFailed("window-overlay expected=exact-button actual=conflicting-hit")
        }
        guard result == .success, let hit, try owned(hit) else { return nil }
        if !CFEqual(hit, overlay) {
            guard let owner = try attribute(hit, kAXWindowAttribute), CFEqual(owner, overlay) else { return nil }
        }
        guard NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0) == number,
              let entries = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              entries.count == 1, let item = entries.first,
              item[kCGWindowNumber as String] as? Int == number,
              item[kCGWindowOwnerPID as String] as? Int == Int(process.processIdentifier),
              item[kCGWindowLayer as String] as? Int == NSWindow.Level.screenSaver.rawValue,
              item[kCGWindowIsOnscreen as String] as? Bool == true,
              let bounds = item[kCGWindowBounds as String] as? NSDictionary,
              CGRect(dictionaryRepresentation: bounds) == screen.frame,
              NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0) == number else { return nil }
        return number
    }

    // A nil target means the synthetic grid owned by this fixture. Resolve
    // the overlay through the same AX and single-window checks as a click.
    func hoverOverlay(at point: CGPoint, above target: NSWindow?, stable: Bool = false,
                      observed: ((Int, Int) -> Void)? = nil) throws -> Int? {
        func read() throws -> Int? {
            let backing = target ?? window
            let location = CGPoint(x: point.x, y: screen.frame.maxY - point.y)
            guard backing.isVisible, backing.isOnActiveSpace, backing.frame.contains(location),
                  backing.windowNumber > 0, NSApp.window(withWindowNumber: backing.windowNumber) === backing,
                  let number = try windowOverlay(at: point) else { return nil }
            let lower = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: number)
            observed?(number, lower)
            return lower == backing.windowNumber ? number : nil
        }
        if stable { return try stableOverlayNumber(step: "hover-grid", read: read) }
        return try read()
    }

    // Bind both points to one panel before moving. The same pinned number
    // also guards the retry click and the preview action until expectClosed.
    func bindRecovery(exposed: CGPoint, overlap: CGPoint) throws -> CGWindowID {
        guard clickedOverlayNumber == nil else { throw RunnerError.desktopBlocked("recovery stale-picker") }
        let number = try stableOverlayNumber(step: "recovery-overlay") {
            guard let rear = try windowOverlay(at: exposed), try windowOverlay(at: overlap) == rear else { return nil }
            return rear
        }
        guard let id = CGWindowID(exactly: number) else { throw RunnerError.desktopBlocked("recovery missing-id") }
        clickedOverlayNumber = number
        return id
    }

    func recoveryGrid() throws -> NSWindow {
        try requireSession()
        guard window.contentView is ColorGrid, window.windowNumber > 0, window.level == .normal,
              NSApp.window(withWindowNumber: window.windowNumber) === window else {
            throw RunnerError.desktopBlocked("recovery-grid expected=original-synthetic-window")
        }
        return window
    }

    func clickWindow(at point: CGPoint, verifyPointer: Bool = false, checkTarget: (Int) throws -> Void) throws {
        try verifyOutputDirectory()
        let number = try stableOverlayNumber(step: "window-click") { try windowOverlay(at: point) }
        guard let overlay else { throw RunnerError.assertionFailed("window-click missing-overlay") }
        for id in ["selection.width", "selection.height", "output.saveAs", "output.copy"] {
            if try find(id, in: overlay) != nil {
                throw RunnerError.assertionFailed("window-click expected=waiting actual=\(id)")
            }
        }
        let modifiers: CGEventFlags = [.maskShift, .maskAlternate, .maskCommand, .maskControl, .maskSecondaryFn]
        try clickOverlayOnce(at: point, frame: CGRect(origin: point, size: .zero), number: number,
                             name: "window-click", verifyPointer: verifyPointer) {
            try checkTarget(number)
            return try self.windowOverlay(at: point) == number && NSEvent.pressedMouseButtons == 0
                && CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty
                && CGEventSource.flagsState(.hidSystemState).intersection(modifiers).isEmpty
        }
        clickedOverlayNumber = number
    }

    // An idle embedded EditorCanvas deliberately passes empty-space hits to
    // WindowActionsView. This exception never applies to an output button.
    private func windowCanvasHits(_ canvas: AXUIElement, frame: CGRect, window: AXUIElement,
                                  preview: Bool, label: String, actual: inout String) throws -> Bool {
        let point = CGPoint(x: frame.midX, y: frame.midY)
        var detail = "stage=\(preview ? "preview" : "editor") expected=AXImage frame=\(frame) pid=\(process.processIdentifier)"
        var accepted = false
        defer {
            actual += " canvasCenter=\(accepted)"
            if !accepted { actual += " \(detail)" }
            if lastCanvasHit != detail {
                print("CANVAS_HIT \(detail) accepted=\(accepted)")
                lastCanvasHit = detail
            }
        }

        func parent(_ element: AXUIElement) throws -> AXUIElement? {
            guard let value = try attribute(element, kAXParentAttribute, optional: true),
                  CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }
        func sameWindow(_ node: AXUIElement) throws -> Bool {
            if CFEqual(node, window) { return true }
            if let top = try attribute(node, kAXTopLevelUIElementAttribute, optional: true),
               !CFEqual(top, window) { return false }
            if let owner = try attribute(node, kAXWindowAttribute, optional: true),
               !CFEqual(owner, window) { return false }
            return true
        }

        // Only follow verified candidate parents. Never read labels or values
        // from the hit, or inspect a foreign process beyond its PID.
        var chain = [canvas]
        var roles = [kAXImageRole]
        for _ in 0...6 {
            guard let node = try parent(chain[chain.count - 1]), try owned(node),
                  !chain.contains(where: { CFEqual($0, node) }), try sameWindow(node) else { break }
            let role = try menu.role(node)
            guard CFEqual(node, window) ? role == kAXWindowRole : role == kAXGroupRole else { break }
            chain.append(node)
            roles.append(role)
            if CFEqual(node, window) { break }
        }
        detail += " chain=\(roles.joined(separator: ">"))"
        // Zero is the image, positive levels are its parents. Only an
        // immediate, noninteractive image/text child is a valid descendant.
        func probe(_ scope: AXUIElement, side: String) throws -> Int? {
            var target: AXUIElement?
            let code = AXUIElementCopyElementAtPosition(scope, Float(point.x), Float(point.y), &target)
            var report = " \(side)={code=\(code.rawValue)"
            defer { detail += report + "}" }
            try checkAccess(code, operation: "window-canvas-\(side)")
            guard code == .success, let target else { report += " no-target"; return nil }
            guard try owned(target) else { report += " pidSame=false redacted"; return nil }
            report += " pidSame=true"
            let role = try menu.role(target)
            report += " role=\(role)"
            guard try sameWindow(target), role != kAXWindowRole || CFEqual(target, window) else {
                report += " windowSame=false redacted"; return nil
            }
            let bounds = try menu.onScreen(target)
            report += " frame=\(bounds.map(String.init(describing:)) ?? "-")"
            if let level = chain.firstIndex(where: { CFEqual($0, target) }) {
                report += " relation=\(level == 0 ? "self" : "ancestor") depth=\(level)"
                guard let bounds, role == roles[level], bounds.contains(frame),
                      level > 0 || bounds == frame else { return nil }
                return level
            }
            var seen = [target]
            for depth in 1...7 {
                guard let next = try parent(seen[seen.count - 1]), try owned(next), try sameWindow(next),
                      !seen.contains(where: { CFEqual($0, next) }) else { break }
                if CFEqual(next, canvas) {
                    report += " relation=descendant depth=\(depth)"
                    guard depth == 1, role == kAXImageRole || role == kAXStaticTextRole,
                          let bounds, frame.contains(bounds), bounds.contains(point),
                          try menu.children(canvas, allowLeaf: true).contains(where: { CFEqual($0, target) }) else { return nil }
                    return -1
                }
                if let level = chain.firstIndex(where: { CFEqual($0, next) }) {
                    report += " relation=other commonAncestor=\(level) depth=\(depth)"
                    return nil
                }
                seen.append(next)
            }
            report += " relation=unverified"
            return nil
        }
        let appHit = Result { try probe(application, side: "app") }
        let systemHit = Result { try probe(AXUIElementCreateSystemWide(), side: "system") }
        let local = try appHit.get()
        let global = try systemHit.get()
        guard let local, let global, let root = chain.last, CFEqual(root, window),
              try owned(canvas), try owned(window), try menu.role(canvas) == kAXImageRole,
              try attribute(canvas, kAXDescriptionAttribute) as? String == label,
              let owner = try attribute(canvas, kAXWindowAttribute), CFEqual(owner, window),
              try sameWindow(canvas), try menu.onScreen(canvas) == frame,
              let focused = try attribute(application, kAXFocusedWindowAttribute), CFEqual(focused, window),
              try sheet(in: window) == nil else { return false }
        if preview {
            let front = try windowOverlay(at: point)
            detail += " overlaySame=\(front != nil && front == clickedOverlayNumber)"
            guard let overlay, CFEqual(overlay, window), let front, front == clickedOverlayNumber else { return false }
        }
        if global <= 0 {
            // As in the scoped sheet check, a verified local ancestor is
            // admissible only with independent confirmation of the content.
            accepted = true
        } else if preview, local == global {
            // Both APIs can return the pass-through container. Prove the
            // reverse path too, excluding any sibling covering the midpoint.
            for index in 1..<chain.count {
                let container = chain[index]
                guard let bounds = try menu.onScreen(container), bounds.contains(frame) else { return false }
                var matches = 0
                for child in try menu.children(container) {
                    guard try owned(child) else { return false }
                    if CFEqual(child, chain[index - 1]) { matches += 1; continue }
                    if let sibling = try menu.onScreen(child), sibling.contains(point) {
                        detail += " overlapping-sibling=true level=\(index)"
                        return false
                    }
                }
                guard matches == 1 else { return false }
            }
            detail += " unique-center-path=true"
            accepted = true
        }
        return accepted
    }

    func verifyWindowCanvasHit(_ canvas: AXUIElement, in window: AXUIElement,
                               preview: Bool, label: String) throws -> CGRect {
        guard try owned(canvas),
              let owner = try attribute(canvas, kAXWindowAttribute), CFEqual(owner, window),
              let frame = try menu.onScreen(canvas) else {
            throw RunnerError.desktopBlocked("window-canvas expected=owned-on-screen-image actual=unverified")
        }
        var actual = "canvas=\(frame)"
        guard try windowCanvasHits(canvas, frame: frame, window: window, preview: preview,
                                   label: label, actual: &actual) else {
            throw RunnerError.desktopBlocked("window-canvas expected=hit-test-throughput actual=\(actual)")
        }
        return frame
    }

    private struct WindowControls {
        let canvas: AXUIElement
        let image: CGRect
        let button: AXUIElement
        let frame: CGRect
    }

    // Only inspect a focused candidate window without a sheet. In particular,
    // never recurse into a Save panel's file browser.
    private func windowControls(in window: AXUIElement, preview: Bool, action: String,
                                actual: inout String) throws -> WindowControls? {
        let label = preview ? "Window screenshot canvas" : "Screenshot canvas"
        var canvas: AXUIElement?
        var button: AXUIElement?
        var images = 0
        func inspect(_ node: AXUIElement) throws {
            for child in try menu.children(node, allowLeaf: true) {
                let identifier = try attribute(child, kAXIdentifierAttribute, optional: true) as? String
                if preview, let identifier, ["selection.width", "selection.height", "selection.lock", "scroll"].contains(identifier) {
                    throw RunnerError.assertionFailed("window-preview expected=fixed-canvas actual=\(identifier)")
                }
                switch try menu.role(child) {
                case kAXSheetRole:
                    throw RunnerError.desktopBlocked("window-controls unexpected-sheet")
                case kAXImageRole:
                    images += 1
                    if try attribute(child, kAXDescriptionAttribute, optional: true) as? String == label {
                        guard canvas == nil else { throw RunnerError.assertionFailed("window-controls duplicate-canvas") }
                        canvas = child
                    }
                case kAXButtonRole:
                    if identifier == action {
                        guard button == nil else { throw RunnerError.assertionFailed("window-controls duplicate-\(action)") }
                        button = child
                    }
                default:
                    try inspect(child)
                }
            }
        }
        try inspect(window)
        actual += " images=\(images) canvas=\(canvas != nil) \(action)=\(button != nil)"
        guard !preview || images == 1, let canvas, let button, try owned(canvas), try owned(button),
              let imageOwner = try attribute(canvas, kAXWindowAttribute), CFEqual(imageOwner, window),
              let owner = try attribute(button, kAXWindowAttribute), CFEqual(owner, window),
              let bounds = try menu.onScreen(window), let image = try menu.onScreen(canvas), bounds.contains(image),
              let frame = try menu.onScreen(button), bounds.contains(frame), !image.intersects(frame),
              try attribute(button, kAXEnabledAttribute) as? Bool == true,
              try windowCanvasHits(canvas, frame: image, window: window, preview: preview, label: label, actual: &actual),
              try menu.centerHits(button, frame: frame, actual: &actual) else { return nil }
        return WindowControls(canvas: canvas, image: image, button: button, frame: frame)
    }

    private func pressWindowOutput(_ controls: WindowControls, in window: AXUIElement,
                                   id: String, overlayNumber: Int? = nil) throws {
        try requireSession()
        try verifyOutputDirectory()
        let button = controls.button, frame = controls.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        var actual = "canvas=\(controls.image) button=\(frame)"
        guard id == "output.saveAs" || (id == "output.editor" && overlayNumber != nil),
              try owned(window), try sheet(in: window) == nil,
              let current = try windowControls(in: window, preview: overlayNumber != nil, action: id, actual: &actual),
              CFEqual(current.canvas, controls.canvas), current.image == controls.image,
              CFEqual(current.button, button), current.frame == frame,
              let original = try find(id, in: window), CFEqual(original, button),
              try controlCenterHits(button, frame: frame, isField: false, step: id, actual: &actual) else {
            throw RunnerError.desktopBlocked("\(id) expected=stable-focused-toolbar actual=\(actual)")
        }
        if let overlayNumber {
            guard try windowOverlay(at: center, exact: button) == overlayNumber else {
                throw RunnerError.desktopBlocked("\(id) changed-overlay")
            }
        } else {
            let system = AXUIElementCreateSystemWide()
            guard try attribute(application, kAXFrontmostAttribute) as? Bool == true,
                  let app = try attribute(system, kAXFocusedApplicationAttribute), CFEqual(app, application),
                  let focused = try attribute(application, kAXFocusedWindowAttribute), CFEqual(focused, window) else {
                throw RunnerError.desktopBlocked("editor-save-as lost-editor-focus")
            }
        }
        guard NSEvent.pressedMouseButtons == 0, try owned(button),
              try attribute(button, kAXIdentifierAttribute) as? String == id,
              try attribute(button, kAXEnabledAttribute) as? Bool == true,
              AXUIElementSetMessagingTimeout(button, 4) == .success else {
            throw RunnerError.desktopBlocked("\(id) target-unavailable")
        }
        let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
        print("STEP_START name=window-\(id) overlay=\(overlayNumber != nil) AXPress=\(result.rawValue) \(actual)")
        try checkAccess(result, operation: id)
        guard result == .success else {
            throw RunnerError.assertionFailed("\(id) expected=AXPress-success actual=\(result.rawValue)")
        }
    }

    func openWindowSavePanel(throughEditor: Bool = false) throws -> (panel: AXUIElement, canvasSize: CGSize) {
        try verifyOutputDirectory()
        guard let overlay else { throw RunnerError.assertionFailed("window-preview missing-overlay") }
        let action = throughEditor ? "output.editor" : "output.saveAs"
        let controls: WindowControls = try menu.wait(
            "window-preview", expected: "one fixed canvas, no size fields or scroll, enabled \(action)", seconds: 8
        ) { actual in
            let panels = try self.windows()
            actual = "windows=\(panels.count)"
            guard panels.count == 1, CFEqual(panels[0], overlay), try self.focusedOverlay(overlay) else { return nil }
            return try self.windowControls(in: overlay, preview: true, action: action, actual: &actual)
        }
        let center = CGPoint(x: controls.frame.midX, y: controls.frame.midY)
        let number = try stableOverlayNumber(step: action) { try windowOverlay(at: center, exact: controls.button) }
        try pressWindowOutput(controls, in: overlay, id: action, overlayNumber: number)
        if !throughEditor { return (try waitForSavePanel(), controls.image.size) }

        guard let width = Int(exactly: controls.image.width * scale),
              let height = Int(exactly: controls.image.height * scale) else {
            throw RunnerError.assertionFailed("window-editor expected=integral-preview actual=\(controls.image.size)")
        }
        let title = "Finepin Editor · \(width) × \(height) px"
        var first: AXUIElement?
        let (editor, outputs): (AXUIElement, WindowControls) = try menu.wait(
            "window-editor", expected: "focused \(title), Screenshot canvas, enabled output.saveAs", seconds: 8
        ) { actual in
            let windows = try self.windows()
            actual = "windows=\(windows.count)"
            guard windows.count == 1, let editor = windows.first, !CFEqual(editor, overlay),
                  try self.owned(editor), try self.menu.role(editor) == kAXWindowRole,
                  try self.sheet(in: editor) == nil else { return nil }
            if let first, !CFEqual(editor, first) { throw RunnerError.assertionFailed("window-editor replaced-window") }
            first = editor
            let observed = try self.attribute(editor, kAXTitleAttribute, optional: true) as? String
            actual += " title=\(observed ?? "-")"
            guard observed == title, try self.attribute(self.application, kAXFrontmostAttribute) as? Bool == true,
                  let focused = try self.attribute(self.application, kAXFocusedWindowAttribute), CFEqual(focused, editor),
                  let controls = try self.windowControls(in: editor, preview: false, action: "output.saveAs",
                                                         actual: &actual) else { return nil }
            return (editor, controls)
        }

        // Cmd-S in the native editor writes directly to a normal folder.
        // The only output action here is the verified Save As button.
        try pressWindowOutput(outputs, in: editor, id: "output.saveAs")
        let panel = try waitForEditorSaveSheet(in: editor, step: "window-editor-sheet")
        return (panel, controls.image.size)
    }

    private func waitForEditorSaveSheet(in editor: AXUIElement, step: String) throws -> AXUIElement {
        try menu.wait(step, expected: "original editor and filename", seconds: 8) { actual in
            guard let panel = try self.sheet(in: editor),
                  let parent = try self.attribute(panel, kAXParentAttribute), CFEqual(parent, editor),
                  let field = try self.editorFilename(in: panel, editor: editor),
                  let name = try self.attribute(field, kAXValueAttribute, optional: true) as? String,
                  name.wholeMatch(of: /^Finepin-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}(\.png)?$/) != nil else { return nil }
            let system = AXUIElementCreateSystemWide()
            guard let app = try self.attribute(system, kAXFocusedApplicationAttribute), CFEqual(app, self.application),
                  let focused = try self.attribute(system, kAXFocusedUIElementAttribute), CFEqual(focused, field) else { return nil }
            self.editorSheet = (editor, panel, field, name)
            actual = "editor-sheet=true default-name=true dual-focus=true"
            return panel
        }
    }
}

extension RegionCaptureFixture {
    func openToolbarEditor(expectedTitle: String) throws -> (window: AXUIElement, saveAs: AXUIElement) {
        let id = "output.editor"
        guard guardedSavePanel, let selectionFrames, try waitForSelection() == selectionFrames, let overlay,
              let button = try find(id, in: overlay), let frame = try menu.onScreen(button) else {
            throw RunnerError.assertionFailed("region-editor expected=stable-selection-and-editor-button actual=missing")
        }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let number = try stableOverlayNumber(step: id) { try windowOverlay(at: center, exact: button) }
        try requireSession()
        try verifyOutputDirectory()
        var detail = ""
        // This panel is nonactivating. Only the candidate or our own grid may remain active.
        let system = AXUIElementCreateSystemWide()
        let host = AXUIElementCreateApplication(getpid())
        guard number == draggedOverlayNumber, try waitForSelection() == selectionFrames,
              let original = try find(id, in: overlay), CFEqual(original, button),
              try owned(button), try menu.role(button) == kAXButtonRole,
              let owner = try attribute(button, kAXWindowAttribute), CFEqual(owner, overlay),
              try menu.onScreen(button) == frame, screen.frame.contains(frame),
              try controlCenterHits(button, frame: frame, isField: false, step: id, actual: &detail),
              try windowOverlay(at: center, exact: button) == number,
              let active = try attribute(system, kAXFocusedApplicationAttribute),
              CFEqual(active, application) || (CFEqual(active, host) && NSApp.isActive),
              NSEvent.pressedMouseButtons == 0, try attribute(button, kAXEnabledAttribute) as? Bool == true,
              AXUIElementSetMessagingTimeout(button, 4) == .success else {
            throw RunnerError.desktopBlocked("region-editor expected=original-focused-toolbar actual=unverified \(detail)")
        }
        let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
        try checkAccess(result, operation: id)
        guard result == .success else {
            throw RunnerError.assertionFailed("region-\(id) expected=AXPress-success actual=\(result.rawValue)")
        }
        print("STEP_PASS name=region-\(id) AXPress=success")
        let controls = try CaptureSettingsE2E.regionEditor(self, replacing: overlay, title: expectedTitle)
        guard let visible = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]],
              visible.contains(where: { $0[kCGWindowOwnerPID as String] as? Int == Int(process.processIdentifier) }),
              !visible.contains(where: { $0[kCGWindowNumber as String] as? Int == number }) else {
            throw RunnerError.assertionFailed("region-editor expected=original-overlay-hidden actual=unverified")
        }
        print("STEP_PASS name=region-editor-handoff hiddenOverlay=\(number)")
        return controls
    }

    func openEditorSavePanel(in editor: AXUIElement, saveAs: AXUIElement) throws -> AXUIElement {
        try verifyOutputDirectory()
        try RegionSavePNGE2E.checkDirectory(directory, previous: [:], newName: nil)
        let panels = try windows()
        var detail = ""
        guard panels.count == 1, CFEqual(panels[0], editor), try owned(editor), try sheet(in: editor) == nil,
              try attribute(application, kAXFrontmostAttribute) as? Bool == true,
              let focused = try attribute(application, kAXFocusedWindowAttribute), CFEqual(focused, editor),
              let controls = try windowControls(in: editor, preview: false, action: "output.saveAs", actual: &detail),
              CFEqual(controls.button, saveAs) else {
            throw RunnerError.desktopBlocked("region-editor expected=original-editor-and-save-as actual=unverified \(detail)")
        }
        try pressWindowOutput(controls, in: editor, id: "output.saveAs")
        return try waitForEditorSaveSheet(in: editor, step: "region-editor-sheet")
    }
}
