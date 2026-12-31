import AppKit
import ApplicationServices

// The system panel may host controls in another process. Follow only the
// candidate's focused sheet and verify the top-level owner of each control.
@MainActor
struct RegionSaveDestination {
    let fixture: RegionCaptureFixture
    let panel: AXUIElement
    let ax: StatusMenu

    init(_ fixture: RegionCaptureFixture, _ panel: AXUIElement) {
        self.fixture = fixture
        self.panel = panel
        ax = StatusMenu(process: fixture.process)
    }

    @discardableResult
    func chooseDirectoryAndVerify(name: String? = nil) throws -> (field: AXUIElement, filename: String) {
        do {
            try requirePanelFocus()
            let field = try focused(in: panel)
            guard let initial = try value(field),
                  initial.wholeMatch(of: /^Finepin-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}(\.png)?$/) != nil else {
                throw blocked("save-name")
            }
            try chooseDirectory(filename: field)
            try verifyDestination(field: field, filename: initial)
            print("STEP_PASS name=verified-save-directory")
            guard let name else { return (field, initial) }
            guard name.hasSuffix(".png"), !name.hasPrefix("."), !name.contains("/"), !name.contains(":") else {
                throw RunnerError.assertionFailed("save-name expected=PNG-basename actual=invalid")
            }
            // Keep the panel's extension visibility while targeting a PNG on disk.
            let filename = initial.hasSuffix(".png") ? name : String(name.dropLast(4))
            try set(field, to: filename)
            try verifyDestination(field: field, filename: filename)
            print("STEP_PASS name=verified-save-name file=\(name)")
            return (field, filename)
        } catch {
            throw panelError(error)
        }
    }

    func verifyDestination(field: AXUIElement, filename: String) throws {
        try requirePanelFocus()
        let locations = try visibleControls(in: panel).filter { try ax.role($0) == kAXPopUpButtonRole }
        guard locations.count == 1, let location = locations.first,
              try owned(location, by: panel), try hittable(location) else { throw blocked("save-controls") }
        let folder = fixture.directory.lastPathComponent
        guard try value(location) == folder, try sheets().isEmpty,
              CFEqual(try focused(in: panel), field), try value(field) == filename,
              try value(location) == folder else { throw blocked("save-basename-and-directory") }
    }

    func panelError(_ error: Error) -> Error {
        guard fixture.process.isRunning else {
            return RunnerError.assertionFailed("save-panel expected=running actual=exited")
        }
        if error is RunnerError { return error }
        return RunnerError.desktopBlocked("save-panel expected=verified-controls actual=\(error)")
    }

    func requirePanelFocus() throws {
        do {
            try fixture.requirePanelFocus(panel)
        } catch RunnerError.assertionFailed {
            throw blocked("focused-save-panel")
        }
    }

    private func chooseDirectory(filename: AXUIElement) throws {
        guard try sheets().isEmpty,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: 5, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 5, keyDown: false) else {
            throw blocked("go-to-folder-shortcut")
        }
        try requirePanelFocus()
        guard CFEqual(try focused(in: panel), filename) else { throw blocked("save-name-focus") }
        for event in [down, up] {
            event.flags = [.maskShift, .maskCommand]
            event.postToPid(fixture.process.processIdentifier)
        }

        let go = try wait("go-to-folder-sheet") { () -> AXUIElement? in
            let children = try sheets()
            guard children.count == 1, let child = children.first,
                  let parent = try ax.attribute(child, kAXParentAttribute), CFEqual(parent, panel),
                  let window = try ax.attribute(fixture.application, kAXFocusedWindowAttribute),
                  CFEqual(window, child), try ax.onScreen(child) != nil else { return nil }
            return child
        }
        let controls = try visibleControls(in: go)
        let buttons = try controls.filter {
            try ax.role($0) == kAXButtonRole && ax.attribute($0, kAXTitleAttribute, optional: true) as? String == "Go"
        }
        let label = try controls.contains {
            guard try ax.role($0) == kAXStaticTextRole,
                  let owner = try ax.attribute($0, kAXTopLevelUIElementAttribute), CFEqual(owner, go) else { return false }
            return try ["Go to the folder:", "Go to Folder"].contains(value($0) ?? "")
        }
        guard buttons.count == 1 || (buttons.isEmpty && label) else { throw blocked("go-to-folder-identity") }
        let field = try focused(in: go)
        guard !CFEqual(field, filename) else { throw blocked("go-to-folder-field") }
        let path = fixture.directory.path
        try set(field, to: path)
        // Never send Return to the application. Only the nested, verified Go
        // sheet may receive a targeted action before the destination is known.
        if let button = buttons.first {
            guard try owned(button, by: go), try hittable(button) else { throw blocked("go-button") }
        }
        let current = try sheets()
        guard current.count == 1, let sheet = current.first, CFEqual(sheet, go), CFEqual(try focused(in: go), field),
              try value(field) == path else { throw blocked("go-to-folder-path") }
        let action = buttons.isEmpty ? kAXConfirmAction : kAXPressAction
        let result = AXUIElementPerformAction(buttons.first ?? field, action as CFString)
        try fixture.checkAccess(result, operation: "go-to-folder")
        guard result == .success else { throw blocked("go-to-folder-action") }
        try wait("return-to-save-sheet") { () -> Void? in
            guard try sheets().isEmpty,
                  let window = try ax.attribute(fixture.application, kAXFocusedWindowAttribute),
                  CFEqual(window, panel),
                  let current = try ax.attribute(fixture.application, kAXFocusedUIElementAttribute, optional: true),
                  CFEqual(current, filename) else { return nil }
            return ()
        }
    }

    func sheets() throws -> [AXUIElement] {
        try ax.children(panel).filter { try ax.role($0) == kAXSheetRole }
    }

    private func wait<T>(_ step: String, _ read: () throws -> T?) throws -> T {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        repeat {
            try StatusItemMenuE2E.requireDesktop()
            guard fixture.process.isRunning else { throw blocked(step) }
            if let result = try read() { return result }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw blocked(step)
    }

    // Do not descend into file lists, sidebars, or menus.
    func visibleControls(in root: AXUIElement, depth: Int = 6) throws -> [AXUIElement] {
        var result: [AXUIElement] = []
        for child in try ax.children(root) {
            switch try ax.role(child) {
            case kAXGroupRole, kAXSplitGroupRole, kAXToolbarRole:
                guard depth > 0 else { throw blocked("save-panel-depth") }
                result += try visibleControls(in: child, depth: depth - 1)
            case kAXButtonRole, kAXPopUpButtonRole, kAXStaticTextRole:
                if try ax.onScreen(child) != nil { result.append(child) }
            default: break
            }
        }
        return result
    }

    func owned(_ control: AXUIElement, by sheet: AXUIElement) throws -> Bool {
        if fixture.guardedSavePanel {
            return try fixture.saveControl(control, belongsTo: sheet, in: panel)
                && ax.attribute(control, kAXEnabledAttribute) as? Bool == true
        }
        guard let owner = try ax.attribute(control, kAXTopLevelUIElementAttribute),
              CFEqual(owner, sheet), try ax.attribute(control, kAXEnabledAttribute) as? Bool == true else { return false }
        return true
    }

    func focused(in sheet: AXUIElement) throws -> AXUIElement {
        try StatusItemMenuE2E.requireDesktop()
        guard fixture.process.isRunning,
              try ax.attribute(fixture.application, kAXFrontmostAttribute) as? Bool == true,
              let window = try ax.attribute(fixture.application, kAXFocusedWindowAttribute), CFEqual(window, sheet),
              let element = try ax.attribute(fixture.application, kAXFocusedUIElementAttribute),
              CFGetTypeID(element) == AXUIElementGetTypeID() else { throw blocked("focused-sheet") }
        let field = element as! AXUIElement
        guard try owned(field, by: sheet), try ax.role(field) == kAXTextFieldRole,
              try ax.onScreen(field) != nil else { throw blocked("focused-field") }
        return field
    }

    func hittable(_ control: AXUIElement) throws -> Bool {
        var detail = ""
        guard let frame = try ax.onScreen(control) else { return false }
        return try ax.centerHits(control, frame: frame, actual: &detail)
    }

    func value(_ element: AXUIElement) throws -> String? {
        try ax.attribute(element, kAXValueAttribute, optional: true) as? String
    }

    func set(_ field: AXUIElement, to string: String) throws {
        let result = AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, string as CFString)
        try fixture.checkAccess(result, operation: "set-field")
        guard result == .success, try value(field) == string else { throw blocked("field-readback") }
    }

    func blocked(_ step: String) -> RunnerError {
        .desktopBlocked("save-panel expected=\(step) actual=unverified")
    }
}
