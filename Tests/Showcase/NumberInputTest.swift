import AppKit

/// A private, unordered AppKit window. Send edits directly to its NSTextView.
/// No activation, global input or screen access. The pasteboard is private.
@main
@MainActor
struct NumberInputTest {
    static let board = NSPasteboard.withUniqueName()

    private final class CountingDefaults: UserDefaults {
        var writes: [Int] = []

        override func set(_ value: Int, forKey key: String) {
            if key == CaptureStylePreferences.Tool.text.widthKey { writes.append(value) }
            super.set(value, forKey: key)
        }
    }

    struct Failure: Error { let line: Int }
    static func check(_ value: Bool, line: Int = #line) throws {
        if !value { throw Failure(line: line) }
    }

    static func main() async {
        do { try await verify() } catch {
            print("FAIL NumberInputTest.swift \(error)")
            exit(1)
        }
    }

    static func verify() async throws {
        _ = NSApplication.shared
        defer { board.releaseGlobally() }
        let suite = "dev.finepin.test.number.\(UUID())"
        guard let defaults = CountingDefaults(suiteName: suite) else { throw Failure(line: #line) }
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = CaptureStylePreferences(defaults)
        let settings = CaptureSettingsWindow(pinMenu: PinModeMenu(preferences: PinPreferences(defaults)), defaults: defaults)
        settings.show()
        let window = settings.fixtureWindow
        defer { window.close() }
        guard let view = window.contentView as? CaptureSettingsView else { throw Failure(line: #line) }
        func find<T: NSView>(_ type: T.Type, _ id: String) throws -> T {
            func search(_ root: NSView) -> T? {
                if let candidate = root as? T, candidate.accessibilityIdentifier() == id { return candidate }
                for child in root.subviews {
                    if let found = search(child) { return found }
                }
                return nil
            }
            guard let result = search(view) else { throw Failure(line: #line) }
            return result
        }
        func focus(_ field: NumberInput) throws -> NSTextView {
            try check(window.makeFirstResponder(field))
            guard let editor = field.currentEditor() as? NSTextView else { throw Failure(line: #line) }
            try check(window.firstResponder === editor && !window.isVisible)
            return editor
        }
        func input(_ text: String, into editor: NSTextView) {
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
        }
        func command(_ selector: Selector, _ editor: NSTextView) {
            editor.doCommand(by: selector)
        }

        let field = try find(NumberInput.self, "settings.rectangle.width")
        let editor = try focus(field)
        try check(editor.string == "4")
        for invalid in ["12px", "-12", "1.2.3", " 5"] {
            input(invalid, into: editor)
            try check(editor.string == "4" && editor.selectedRange() == NSRange(location: 0, length: 1))
        }
        try check(board.setString("12px", forType: .string))
        _ = editor.readSelection(from: board, type: .string)
        try check(editor.string == "4" && editor.selectedRange() == NSRange(location: 0, length: 1))
        board.clearContents()
        try check(board.setString("００１２", forType: .string))
        try check(editor.readSelection(from: board, type: .string))
        try check(editor.string == "0012")
        editor.selectAll(nil)
        board.clearContents()
        let copied = editor.writeSelection(to: board, types: editor.writablePasteboardTypes)
        try check(copied && board.string(forType: .string) == "0012")
        input("1", into: editor)
        try await Task.sleep(for: .milliseconds(150))
        input("0012.987", into: editor)
        try await Task.sleep(for: .milliseconds(300))
        try check(preferences.width(.rectangle) == 4)
        try await Task.sleep(for: .milliseconds(200))
        try check(preferences.width(.rectangle) == 12 && editor.string == "12" && window.firstResponder === editor)
        editor.selectAll(nil)
        editor.setMarkedText("xia", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: editor.selectedRange())
        editor.insertText("xx", replacementRange: editor.markedRange())
        try check(editor.string == "12" && editor.selectedRange() == NSRange(location: 0, length: 2))
        input("17", into: editor)
        command(#selector(NSResponder.insertNewline(_:)), editor)
        try check(preferences.width(.rectangle) == 17)
        input("20", into: editor)
        command(#selector(NSResponder.cancelOperation(_:)), editor)
        try await Task.sleep(for: .milliseconds(450))
        try check(field.stringValue == "17" && preferences.width(.rectangle) == 17)
        print("PASS draft rejection and selection, debounce, truncation, Return and Escape")

        let block = try find(NumberInput.self, "settings.mosaic.width")
        let error = try find(NSTextField.self, "settings.mosaic.error")
        let number = try focus(block)
        input("2", into: number)
        command(#selector(NSResponder.moveUpAndModifySelection(_:)), number)
        try check(number.string == "12" && preferences.width(.mosaic) == 12)
        command(#selector(NSResponder.moveUp(_:)), number)
        try check(number.string == "13" && preferences.width(.mosaic) == 13)
        input("65", into: number)
        try check(window.makeFirstResponder(nil))
        try check(error.stringValue.contains("64 px") && block.stringValue == "65" && preferences.width(.mosaic) == 13)
        let correcting = try focus(block)
        input("64", into: correcting)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        try check(preferences.width(.mosaic) == 64 && error.stringValue.isEmpty)
        input("54", into: correcting)
        view.reload()
        try check(correcting.string == "54")
        preferences.setWidth(32, for: .mosaic)
        view.reload()
        try await Task.sleep(for: .milliseconds(450))
        try check(block.stringValue == "32" && preferences.width(.mosaic) == 32)
        print("PASS immediate steps, invalid blur, window blur, unchanged reload and external replacement")

        let arrow = try find(NumberInput.self, "settings.arrow.width")
        let composing = try focus(arrow)
        input("8", into: composing)
        composing.selectAll(nil)
        composing.setMarkedText("shi", selectedRange: NSRange(location: 3, length: 0),
                                replacementRange: composing.selectedRange())
        try check(composing.hasMarkedText())
        try await Task.sleep(for: .milliseconds(450))
        try check(preferences.width(.arrow) == 4)
        composing.insertText("１９", replacementRange: composing.markedRange())
        try check(composing.string == "19" && preferences.width(.arrow) == 4)
        let green = try find(NSButton.self, "settings.arrow.green")
        green.performClick(nil)
        try check(arrow.currentEditor() == nil && preferences.width(.arrow) == 19 && preferences.color(.arrow) == 3)
        try await Task.sleep(for: .milliseconds(450))
        try check(preferences.width(.arrow) == 19 && preferences.color(.arrow) == 3 && !window.isVisible)
        print("PASS marked input, full-width confirmation and palette focus transfer")

        let line = try find(NumberInput.self, "settings.line.width")
        let lineIssue = try find(NSTextField.self, "settings.line.error")
        let lineBlue = try find(NSButton.self, "settings.line.blue")
        lineBlue.performClick(nil)
        let lineEditor = try focus(line)
        try check(lineEditor.string == "4" && preferences.color(.line) == 4)
        for value in [1, 9999, 8, 0, 10000] {
            input(String(value), into: lineEditor)
            command(#selector(NSResponder.insertNewline(_:)), lineEditor)
            if (1...9999).contains(value) {
                try check(preferences.width(.line) == value && lineIssue.stringValue.isEmpty)
            } else {
                try check(preferences.width(.line) == 8 && lineIssue.stringValue.contains("9999 px"))
            }
        }
        try check(window.makeFirstResponder(nil))
        try check(line.stringValue == "10000" && preferences.width(.line) == 8 && preferences.color(.line) == 4)
        try check(preferences.width(.arrow) == 19 && preferences.color(.arrow) == 3 && !window.isVisible)
        print("PASS line width bounds, Return, invalid input and independent color")

        let highlight = try find(NumberInput.self, "settings.regionHighlight.width")
        let highlightError = try find(NSTextField.self, "settings.regionHighlight.error")
        let highlightEditor = try focus(highlight)
        try check(highlightEditor.string == "0")
        for value in [6, 9999, 0, 10000] {
            input(String(value), into: highlightEditor)
            command(#selector(NSResponder.insertNewline(_:)), highlightEditor)
            if value <= 9999 {
                try check(preferences.width(.regionHighlight) == value && highlightError.stringValue.isEmpty)
            } else {
                try check(preferences.width(.regionHighlight) == 0 && highlightError.stringValue.contains("9999 px"))
            }
        }
        command(#selector(NSResponder.cancelOperation(_:)), highlightEditor)
        try check(highlight.stringValue == "0")
        input("6", into: try focus(highlight))
        try find(NSButton.self, "settings.regionHighlight.blue").performClick(nil)
        try check(preferences.width(.regionHighlight) == 6 && preferences.color(.regionHighlight) == 4)
        try check(preferences.width(.line) == 8 && preferences.width(.arrow) == 19)
        print("PASS highlight zero, upper bound, rejected overflow, Escape, blur and independent color")

        let text = try find(NumberInput.self, "settings.text.width")
        let issue = try find(NSTextField.self, "settings.text.error")
        let textEditor = try focus(text)
        try check(textEditor.string == "24" && text.accessibilityLabel() == "Font size")
        input("144", into: textEditor)
        command(#selector(NSResponder.insertNewline(_:)), textEditor)
        input("145", into: textEditor)
        command(#selector(NSResponder.insertNewline(_:)), textEditor)
        try check(issue.stringValue.contains("144 pt") && preferences.width(.text) == 144)
        input("7", into: textEditor)
        let blue = try find(NSButton.self, "settings.text.blue")
        blue.performClick(nil)
        try check(text.currentEditor() == nil && text.stringValue == "7" && issue.stringValue.contains("144 pt"))
        try check(preferences.color(.text) == 4 && preferences.width(.text) == 144)
        let editing = try focus(text)
        input("8", into: editing)
        command(#selector(NSResponder.insertNewline(_:)), editing)
        try check(issue.stringValue.isEmpty && preferences.width(.text) == 8)
        editing.selectAll(nil)
        editing.setMarkedText("san", selectedRange: NSRange(location: 3, length: 0),
                              replacementRange: editing.selectedRange())
        try await Task.sleep(for: .milliseconds(450))
        try check(preferences.width(.text) == 8 && editing.hasMarkedText())
        editing.insertText("３０", replacementRange: editing.markedRange())
        try check(editing.string == "30" && preferences.width(.text) == 8)
        let violet = try find(NSButton.self, "settings.text.purple")
        violet.performClick(nil)
        try check(text.currentEditor() == nil && preferences.color(.text) == 5 && preferences.width(.text) == 30)
        try check(defaults.writes == [144, 8, 30])
        print("PASS text size limits, invalid blur, independent palette, marked text and immediate commit")

        try verifyTextStyles(preferences)

        // Count both field submissions and actual writes after the timer and Tab.
        var submissions: [Int] = []
        let probe = NumberInput(value: 30, range: 8...144, label: "Font size", unit: "pt", errorLabel: issue) {
            submissions.append($0)
            preferences.setWidth($0, for: .text)
        }
        probe.frame = CGRect(x: 0, y: 0, width: 60, height: 24)
        view.addSubview(probe)
        probe.nextKeyView = field
        let timed = try focus(probe)
        input("1", into: timed)
        try await Task.sleep(for: .milliseconds(125))
        input("12", into: timed)
        try await Task.sleep(for: .milliseconds(310))
        try check(submissions.isEmpty && defaults.writes == [144, 8, 30])
        try await Task.sleep(for: .milliseconds(175))
        try check(window.firstResponder === timed && submissions == [12] && defaults.writes == [144, 8, 30, 12])
        command(#selector(NSResponder.insertTab(_:)), timed)
        try check(window.firstResponder !== timed && probe.currentEditor() == nil)
        try await Task.sleep(for: .milliseconds(450))
        try check(submissions == [12] && defaults.writes == [144, 8, 30, 12] && !window.isVisible)
        print("PASS one timed submission, one defaults write and no duplicate after Tab")

        let beforeClose = try focus(text)
        input("144", into: beforeClose)
        command(#selector(NSResponder.insertNewline(_:)), beforeClose)
        input("145", into: beforeClose)
        command(#selector(NSResponder.insertNewline(_:)), beforeClose)
        try check(window.makeFirstResponder(nil))
        view.reload()
        try check(text.stringValue == "145" && issue.stringValue.contains("144 pt") && preferences.width(.text) == 144)
        window.close()
        settings.show()
        try check(settings.fixtureWindow === window && window.contentView === view && !window.isVisible)
        print("T13 reopened", text.stringValue, "error", issue.stringValue, "saved", preferences.width(.text))
        try check(text.stringValue == "144" && issue.stringValue.isEmpty && preferences.color(.text) == 5)
        try check(line.stringValue == "8" && lineIssue.stringValue.isEmpty && preferences.color(.line) == 4)
        let pending = try focus(text)
        input("31", into: pending)
        window.close()
        settings.show()
        try await Task.sleep(for: .milliseconds(450))
        try check(text.stringValue == "31" && preferences.width(.text) == 31 && issue.stringValue.isEmpty)
        try check(defaults.writes.suffix(2) == [144, 31] && !window.isVisible)
        print("PASS invalid blur persists until close, same-window reopen restores saved size and a pending edit saves once")
    }
}
