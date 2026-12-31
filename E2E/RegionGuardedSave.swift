import AppKit
import ApplicationServices

// Only explicit opt-ins use the hardware event tap. The original panel,
// its controls and the private directory stay bound throughout the operation.
extension RegionSaveDestination {
    private struct Target {
        let filename: AXUIElement
        let location: AXUIElement
        let save: AXUIElement
        let initial: String
        let path: String
        var input: PostedShortcut
    }

    func cancelInPrivateDirectory() throws {
        do {
            var target = try navigate()
            try set(target.filename, to: target.initial)
            let escape = try pair(53, source: target.input.source)
            try verify(target, name: target.initial, output: nil)
            target.input.escapeInterval = post(escape)
            print("STEP_START name=save-escape pairs=1")
            RunLoop.current.run(until: Date().addingTimeInterval(0.125))
            try requireQuietAfterShortcut(target.input, phase: "escape")
        } catch { throw panelError(error) }
    }

    func saveInPrivateDirectory(name: String, previous: [String: Data]) throws -> AXError {
        do {
            guard previous == fixture.verifiedOutputs else { throw blocked("same-verified-outputs") }
            try fixture.requireNewOutput(name)
            let target = try navigate()
            let text = target.initial.hasSuffix(".png") ? name : String(name.dropLast(4))
            try set(target.filename, to: text)
            try verify(target, name: text, output: name)
            let result = AXUIElementPerformAction(target.save, kAXPressAction as CFString)
            print("STEP_START name=verified-save-destination file=\(name) AXPress=\(result.rawValue)")
            return result
        } catch { throw panelError(error) }
    }

    private func checkFiles() throws {
        try fixture.verifyOutputDirectory()
        try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: fixture.verifiedOutputs, newName: nil)
        try fixture.verifyOutputDirectory()
    }

    private func locationButton() throws -> AXUIElement {
        let locations = try visibleControls(in: panel).filter { try ax.role($0) == kAXPopUpButtonRole }
        guard locations.count == 1, let location = locations.first,
              try owned(location, by: panel) else { throw blocked("unique-location") }
        return location
    }

    private func checkLocation(_ target: Target, returningFromGo: Bool = false) throws {
        guard target.path == folderPath, CFEqual(try locationButton(), target.location),
              try value(target.location) == fixture.directory.lastPathComponent else { throw blocked("original-location") }
        // Most native panels expose only the leaf name. Never ignore a
        // conflicting full path if the system does provide one.
        for element in [panel, target.location] {
            for attribute in [kAXURLAttribute, kAXDocumentAttribute, "AXPath", "AXFilename"] {
                guard let raw = try ax.attribute(element, attribute, optional: true) else { continue }
                let text = (raw as? URL)?.absoluteString ?? (raw as? String)
                let expected = fixture.directory.absoluteString
                guard let text, [target.path, fixture.directory.path, expected, String(expected.dropLast())].contains(text) else {
                    throw blocked("conflicting-location")
                }
            }
        }
        try fixture.verifyRegionHit(target.location, panel: panel, returningFromGo: returningFromGo)
    }

    private func verify(_ target: Target, name: String, output: String?) throws {
        try requireShortcutFocus(target.filename, initial: name)
        try checkLocation(target)
        try checkFiles()
        guard CFEqual(try saveButton(), target.save), try owned(target.save, by: panel) else {
            throw blocked("same-enabled-save")
        }
        try fixture.verifyRegionHit(target.save, panel: panel)
        // Recheck after both hit tests, which may cross process boundaries.
        guard CFEqual(try locationButton(), target.location),
              try value(target.location) == fixture.directory.lastPathComponent,
              CFEqual(try saveButton(), target.save), try owned(target.save, by: panel),
              CGPreflightPostEventAccess() else { throw blocked("save-controls-changed") }
        try requireShortcutFocus(target.filename, initial: name)
        try fixture.verifyOutputDirectory()
        if let output { try fixture.requireNewOutput(output) }
        try requireQuietAfterShortcut(target.input, phase: "before-action")
    }

    private func navigate() throws -> Target {
        guard fixture.guardedSavePanel else { throw blocked("guarded-save-panel") }
        try checkFiles()
        let filename = try fixture.requirePanelFocus(panel)
        guard let initial = try value(filename),
              initial.wholeMatch(of: /^Finepin-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}(\.png)?$/) != nil else {
            throw blocked("save-name")
        }
        try fixture.checkOriginalEditorFilename(filename, name: initial)
        let location = try locationButton()
        guard let initialDirectory = try value(location), !initialDirectory.isEmpty else {
            throw blocked("go-initial-location")
        }
        let alreadyHere = initialDirectory == fixture.directory.lastPathComponent
        guard !alreadyHere || !fixture.verifiedOutputs.isEmpty else { throw blocked("fresh-directory") }
        print("STEP_PASS name=go-initial-location matches=\(alreadyHere)")
        let save = try saveButton()
        guard try owned(save, by: panel) else { throw blocked("enabled-save") }
        try requireShortcutFocus(filename, initial: initial)
        try set(filename, to: "")
        for _ in 1...3 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.13))
            try noSave(filename, save: save)
            try requireShortcutFocus(filename, initial: "")
        }
        print("STEP_PASS name=empty-name-save-disabled samples=3")
        var sent = try sendFolderShortcut(filename: filename, initial: "")
        // Only observations may retry when the remote panel is materializing.
        let go: AXUIElement = try ax.wait("go-to-folder-sheet", expected: "one focused nested sheet", seconds: 3) { actual in
            let children = try sheets()
            actual = "sheets=\(children.count)"
            guard children.count <= 1 else { throw blocked("unique-go-to-folder-sheet") }
            guard let child = children.first,
                  let parent = try ax.attribute(child, kAXParentAttribute), CFEqual(parent, panel),
                  let window = try ax.attribute(fixture.application, kAXFocusedWindowAttribute),
                  CFEqual(window, child), try ax.onScreen(child) != nil else { return nil }
            return child
        }
        let field = try focused(in: go)
        guard !CFEqual(field, filename) else { throw blocked("go-to-folder-field") }
        try verifyFolderPrompt(go, field: field)
        try noSave(filename, save: save, under: go)
        try requireQuietAfterShortcut(sent, phase: "before-fill")
        let enteredPath = folderPath
        try editFolderSuffix(go, field: field, sent: &sent)
        let events = try pair(36, source: sent.source)
        // Verify the exact path and both focus sources across the native
        // completion delay. Keep Save disabled even if the child disappears.
        for _ in 1...3 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.31))
            try noSave(filename, save: save, under: go)
            try verifyFolderPrompt(go, field: field)
            guard CGPreflightPostEventAccess(), try ax.onScreen(go) != nil,
                  let path = try value(field), path.utf8.elementsEqual(enteredPath.utf8) else {
                throw blocked("go-return-path")
            }
            try checkFiles()
            try requireSystemFocus(field)
            try requireQuietAfterShortcut(sent, phase: "before-return")
        }
        sent.confirmInterval = post(events)
        print("STEP_START name=go-return pairs=1")
        RunLoop.current.run(until: Date().addingTimeInterval(0.125))
        try requireQuietAfterShortcut(sent, phase: "return")
        try ax.wait("return-to-save-sheet", expected: "original filename field", seconds: 3) { actual -> Void? in
            let children = try sheets()
            actual = "sheets=\(children.count)"
            guard children.isEmpty || (children.count == 1 && CFEqual(children[0], go)) else {
                throw blocked("unexpected-sheet")
            }
            guard children.isEmpty, let window = try ax.attribute(fixture.application, kAXFocusedWindowAttribute),
                  CFEqual(window, panel),
                  let current = try ax.attribute(fixture.application, kAXFocusedUIElementAttribute, optional: true),
                  CFEqual(current, filename) else { return nil }
            return ()
        }
        let target = Target(filename: filename, location: location, save: save, initial: initial, path: enteredPath, input: sent)
        // During the remote view transition both hit tests may report
        // notImplemented without an element. Never retry a conflicting hit.
        guard let frame = try ax.onScreen(location) else { throw blocked("go-location-frame") }
        for attempt in 1...3 {
            try requireShortcutFocus(filename, initial: "")
            try noSave(filename, save: save)
            try requireQuietAfterShortcut(sent, phase: "location")
            guard try ax.onScreen(location) == frame else { throw blocked("go-location-moved") }
            do {
                try checkLocation(target, returningFromGo: true)
                break
            } catch RegionCaptureFixture.PendingLocationHit.unavailable {
                guard attempt < 3 else { throw blocked("go-location-hit") }
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            }
        }
        try checkFiles()
        try requireShortcutFocus(filename, initial: "")
        try requireQuietAfterShortcut(sent, phase: "after-confirm")
        print("STEP_PASS name=verified-save-directory")
        return target
    }

    private func pair(_ key: CGKeyCode, source: CGEventSource) throws -> [CGEvent] {
        try [true, false].map { down -> CGEvent in
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down),
                  event.getIntegerValueField(.eventSourceStateID) == Int64(source.sourceStateID.rawValue),
                  event.getIntegerValueField(.keyboardEventKeycode) == Int64(key),
                  event.type == (down ? .keyDown : .keyUp) else { throw blocked("panel-key-pair") }
            event.flags = []
            if key == 44 {
                var slash = UniChar(47)
                event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &slash)
            }
            return event
        }
    }

    private func post(_ events: [CGEvent]) -> ClosedRange<TimeInterval> {
        let start = ProcessInfo.processInfo.systemUptime
        for event in events {
            event.timestamp = DispatchTime.now().uptimeNanoseconds
            event.post(tap: .cghidEventTap)
        }
        return start...ProcessInfo.processInfo.systemUptime
    }

    private func saveButton() throws -> AXUIElement {
        let buttons = try visibleControls(in: panel).filter {
            try ax.role($0) == kAXButtonRole && ax.attribute($0, kAXTitleAttribute, optional: true) as? String == "Save"
        }
        guard buttons.count == 1, let save = buttons.first else { throw blocked("unique-save-button") }
        if let designated = try ax.attribute(panel, kAXDefaultButtonAttribute, optional: true), !CFEqual(designated, save) {
            throw blocked("save-default")
        }
        return save
    }

    private func noSave(_ name: AXUIElement, save: AXUIElement, under go: AXUIElement? = nil) throws {
        try fixture.verifyOutputDirectory()
        guard CFEqual(try saveButton(), save),
              try fixture.saveControl(name, belongsTo: panel, in: panel, under: go),
              try fixture.saveControl(save, belongsTo: panel, in: panel, under: go) else {
            throw blocked("original-filename-and-save")
        }
        let empty = try value(name) == ""
        let disabled = try ax.attribute(save, kAXEnabledAttribute) as? Bool == false
        guard empty && disabled else {
            print("GO_SAVE_GUARD nested=\(go != nil) empty=\(empty) disabled=\(disabled)")
            throw blocked("empty-filename-disabled-save")
        }
    }

    // A single real slash completes the absolute path to the fixture directory.
    private func editFolderSuffix(_ go: AXUIElement, field: AXUIElement, sent: inout PostedShortcut) throws {
        let prefix = fixture.directory.path
        let path = folderPath
        guard path.wholeMatch(of: #/^/private/tmp/AX6-[a-f0-9]{24}/$/#) != nil else { throw blocked("go-edit-fixture") }
        func checkField(_ expected: String?) throws {
            try fixture.verifyOutputDirectory()
            guard ProcessInfo.processInfo.environment["FINEPIN_AUTHORIZED_FIXTURE_DESKTOP"] == "1",
                  CGPreflightPostEventAccess() else { throw blocked("go-edit-authorization") }
            try verifyFolderPrompt(go, field: field)
            if let expected {
                guard let text = try value(field), text.utf8.elementsEqual(expected.utf8) else {
                    throw blocked("go-edit-value")
                }
            }
        }
        try checkField(nil)
        try requireQuietAfterShortcut(sent, phase: "before-prefix")
        try set(field, to: prefix)
        try checkField(prefix)
        var end = CFRange(location: prefix.utf16.count, length: 0)
        guard let range = AXValueCreate(.cfRange, &end) else { throw blocked("go-edit-range") }
        try requireQuietAfterShortcut(sent, phase: "before-caret")
        let placed = AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, range)
        try fixture.checkAccess(placed, operation: "go-edit-caret")
        guard placed == .success else { throw blocked("go-edit-caret") }

        let events = try pair(44, source: sent.source)
        RunLoop.current.run(until: Date().addingTimeInterval(0.125))
        try checkField(prefix)
        var observed = CFRange()
        guard let raw = try ax.attribute(field, kAXSelectedTextRangeAttribute),
              CFGetTypeID(raw) == AXValueGetTypeID(),
              AXValueGetValue(raw as! AXValue, .cfRange, &observed),
              observed.location == end.location, observed.length == 0 else { throw blocked("go-edit-selection") }
        guard CFEqual(try focused(in: go), field), let text = try value(field),
              text.utf8.elementsEqual(prefix.utf8) else { throw blocked("go-edit-preflight") }
        try requireSystemFocus(field)
        try fixture.verifyOutputDirectory()
        try requireQuietAfterShortcut(sent, phase: "before-edit")
        sent.editInterval = post(events)
        RunLoop.current.run(until: Date().addingTimeInterval(0.125))
        try checkField(path)
        try requireQuietAfterShortcut(sent, phase: "after-edit")
    }

    private func verifyFolderPrompt(_ go: AXUIElement, field: AXUIElement) throws {
        let children = try ax.children(go)
        let roles = try children.map { try ax.role($0) }
        let fields = children.indices.filter { roles[$0] == kAXTextFieldRole }
        let buttons = children.indices.filter { roles[$0] == kAXButtonRole }
        let labels = children.indices.filter { roles[$0] == kAXStaticTextRole }
        guard fields.count == 1, CFEqual(children[fields[0]], field),
              CFEqual(try focused(in: go), field) else { throw blocked("go-original-prompt-focus") }
        for control in [panel, go, field] {
            var pid: pid_t = 0
            let result = AXUIElementGetPid(control, &pid)
            try fixture.checkAccess(result, operation: "go-prompt-owner")
            guard result == .success, pid == fixture.process.processIdentifier else { throw blocked("go-original-pid") }
        }
        // The suggestions area may appear or disappear as the path resolves.
        // Identify the same Go prompt without entering that list or inspecting its contents.
        let allowed = [kAXTextFieldRole, kAXStaticTextRole, kAXButtonRole, kAXScrollAreaRole]
        guard buttons.count == 1, labels.count == 1, roles.allSatisfy(allowed.contains) else {
            throw blocked("go-prompt-or-folder-error")
        }
        let close = children[buttons[0]]
        let label = children[labels[0]]
        guard try fixture.saveControl(label, belongsTo: go, in: panel),
              try fixture.saveControl(close, belongsTo: go, in: panel),
              let parent = try ax.attribute(field, kAXParentAttribute), CFEqual(parent, go),
              let labelParent = try ax.attribute(label, kAXParentAttribute), CFEqual(labelParent, go),
              let buttonParent = try ax.attribute(close, kAXParentAttribute), CFEqual(buttonParent, go),
              let prompt = try value(label) else {
            throw blocked("go-to-folder-identity")
        }
        if !["Go to the folder:", "Go to Folder"].contains(prompt) {
            guard prompt.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)).isEmpty,
                  try ax.attribute(close, kAXTitleAttribute, optional: true) as? String == "",
                  try ax.attribute(close, kAXDescriptionAttribute, optional: true) as? String == "Close" else {
                throw blocked("go-to-folder-identity")
            }
        } else if try ax.onScreen(label) == nil { throw blocked("go-to-folder-label") }
        var actions: CFArray?
        let result = AXUIElementCopyActionNames(field, &actions)
        try fixture.checkAccess(result, operation: "go-to-folder-actions")
        guard result == .success, (actions as? [String])?.contains(kAXConfirmAction) == true else {
            throw blocked("go-to-folder-confirm")
        }
        try requireSystemFocus(field)
    }

    private func requireShortcutFocus(_ filename: AXUIElement, initial: String) throws {
        try requirePanelFocus()
        guard try sheets().isEmpty, CFEqual(try focused(in: panel), filename),
              try value(filename) == initial else { throw blocked("save-name-focus") }
        try requireSystemFocus(filename)
    }

    private func requireSystemFocus(_ expected: AXUIElement) throws {
        let system = AXUIElementCreateSystemWide()
        guard let app = try ax.attribute(system, kAXFocusedApplicationAttribute, optional: true),
              CFEqual(app, fixture.application),
              let field = try ax.attribute(system, kAXFocusedUIElementAttribute, optional: true),
              CFEqual(field, expected) else { throw blocked("go-to-folder-system-focus") }
    }

    private func keysReleased(_ state: CGEventSourceStateID) -> Bool {
        let modifiers: CGEventFlags = [.maskAlternate, .maskCommand, .maskControl, .maskShift, .maskSecondaryFn, .maskAlphaShift]
        return CGEventSource.flagsState(state).intersection(modifiers).isEmpty
            && !(0...127).contains { CGEventSource.keyState(state, key: CGKeyCode($0)) }
    }

    private struct PostedShortcut {
        let source: CGEventSource
        let before: [ShortcutCounts]
        let interval: ClosedRange<TimeInterval>
        let anyInput: CGEventType
        var editInterval: ClosedRange<TimeInterval>?
        var confirmInterval: ClosedRange<TimeInterval>?
        var escapeInterval: ClosedRange<TimeInterval>?
    }

    private func sendFolderShortcut(filename: AXUIElement, initial: String) throws -> PostedShortcut {
        // The remote save panel can ignore PID-directed shortcuts. Send one
        // system shortcut only while the exact filename field keeps focus.
        try requireShortcutFocus(filename, initial: initial)
        guard NSEvent.pressedMouseButtons == 0, keysReleased(.combinedSessionState), keysReleased(.hidSystemState),
              let source = CGEventSource(stateID: .privateState),
              let anyInput = CGEventType(rawValue: UInt32.max) else { throw blocked("go-to-folder-initial-input") }
        let state = source.sourceStateID
        guard state != .combinedSessionState, state != .hidSystemState, state != .privateState,
              keysReleased(state) else { throw blocked("go-to-folder-private-source") }
        let start = ProcessInfo.processInfo.systemUptime
        let states: [CGEventSourceStateID] = [state, .hidSystemState, .combinedSessionState]
        let baseline = states.map(ShortcutCounts.init)
        // Build the entire balanced chord on one private source before posting
        // anything. Never synthesize a release for an existing session key.
        let chord: [(CGKeyCode, Bool, CGEventFlags)] = [
            (56, true, .maskShift), (55, true, [.maskShift, .maskCommand]),
            (5, true, [.maskShift, .maskCommand]), (5, false, [.maskShift, .maskCommand]),
            (55, false, .maskShift), (56, false, [])
        ]
        let events = try chord.map { key, pressed, flags -> CGEvent in
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: pressed),
                  event.getIntegerValueField(.eventSourceStateID) == Int64(state.rawValue),
                  event.getIntegerValueField(.keyboardEventKeycode) == Int64(key),
                  event.type == (key == 5 ? (pressed ? .keyDown : .keyUp) : .flagsChanged) else {
                throw blocked("go-to-folder-shortcut")
            }
            event.flags = flags
            return event
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.125))
        try requireShortcutFocus(filename, initial: initial)
        let before = states.map(ShortcutCounts.init)
        guard before == baseline else { throw blocked("go-to-folder-pre-counts") }
        guard fixture.process.isRunning, NSEvent.pressedMouseButtons == 0,
              states.allSatisfy(keysReleased) else { throw blocked("go-to-folder-pre-release") }
        guard ProcessInfo.processInfo.systemUptime - start >= 0.12,
              states.dropFirst().allSatisfy({ state in
                  let age = CGEventSource.secondsSinceLastEventType(state, eventType: anyInput)
                  return age.isFinite && age >= ProcessInfo.processInfo.systemUptime - start
              }) else { throw blocked("go-to-folder-pre-quiet") }

        let sent = PostedShortcut(source: source, before: before, interval: post(events), anyInput: anyInput)
        print("STEP_START name=go-to-folder-shortcut pairs=1")
        RunLoop.current.run(until: Date().addingTimeInterval(0.125))
        try requireQuietAfterShortcut(sent, phase: "release")
        return sent
    }

    // The dispatch interval can reset all three clocks. Count exactly one
    // chord per source and require silence from the end of dispatch onward.
    private func requireQuietAfterShortcut(_ sent: PostedShortcut, phase: String) throws {
        defer { withExtendedLifetime(sent.source) {} }
        let last = sent.escapeInterval ?? sent.confirmInterval ?? sent.editInterval ?? sent.interval
        guard fixture.process.isRunning, NSEvent.pressedMouseButtons == 0,
              sent.source.sourceStateID == sent.before.first?.state,
              last.upperBound > last.lowerBound,
              ProcessInfo.processInfo.systemUptime - last.upperBound >= 0.12 else {
            throw blocked("go-to-folder-\(phase)-state")
        }
        let pairs = 1 + [sent.editInterval, sent.confirmInterval, sent.escapeInterval].compactMap { $0 }.count
        for before in sent.before {
            let state = before.state
            let up = keysReleased(state)
            let current = ShortcutCounts(state)
            let counts = current.matchesChord(since: before, pairs: Int64(pairs))
            let quiet = [CGEventType.keyDown, .keyUp, .flagsChanged, sent.anyInput].allSatisfy { type in
                let interval = type == .flagsChanged ? sent.interval : last
                return RegionInputTiming.matches(interval, read: {
                    let begin = ProcessInfo.processInfo.systemUptime
                    let age = CGEventSource.secondsSinceLastEventType(state, eventType: type)
                    return (begin, age, ProcessInfo.processInfo.systemUptime)
                }, unchanged: {
                    fixture.process.isRunning && NSEvent.pressedMouseButtons == 0
                        && sent.source.sourceStateID == sent.before.first?.state
                        && sent.before.allSatisfy { snapshot in
                            keysReleased(snapshot.state)
                                && ShortcutCounts(snapshot.state).matchesChord(since: snapshot, pairs: Int64(pairs))
                        }
                })
            }
            guard up, counts, quiet else {
                let source = state == .hidSystemState ? "hid" : (state == .combinedSessionState ? "session" : "own")
                print("GO_CLOCK phase=\(phase) source=\(source) released=\(up) exactCounts=\(counts)"
                      + " pointerChanged=\(current.pointer != before.pointer) quiet=\(quiet)")
                throw blocked("go-to-folder-\(phase)-input")
            }
        }
    }

    private struct ShortcutCounts: Equatable {
        let state: CGEventSourceStateID
        let keyboard: [UInt32]
        let pointer: [UInt32]

        init(_ state: CGEventSourceStateID) {
            self.state = state
            func counts(_ types: [CGEventType]) -> [UInt32] {
                types.map { CGEventSource.counterForEventType(state, eventType: $0) }
            }
            keyboard = counts([.keyDown, .keyUp, .flagsChanged])
            pointer = counts([.mouseMoved, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                              .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged,
                              .otherMouseDragged, .scrollWheel, .tabletPointer, .tabletProximity])
        }

        func matchesChord(since before: Self, pairs: Int64) -> Bool {
            state == before.state && pointer == before.pointer
                && zip(keyboard, before.keyboard).map { Int64($0) - Int64($1) } == [pairs, pairs, 4]
        }
    }

    private var folderPath: String { fixture.directory.path + "/" }
}
