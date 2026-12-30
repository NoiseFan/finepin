import AppKit

/// A field editor owned by one setting. Marked text belongs to the input
/// method until it commits, even when its intermediate spelling is not numeric.
@MainActor
private final class NumberEditor: NSTextView {
    weak var input: NumberInput?
    private var beforeComposition: (String, NSRange)?
    private var replacingMarkedText = false
    private(set) var handlingCandidateKey = false

    // This menu-bar app has no Edit menu to route standard text shortcuts.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard window?.firstResponder === self, !hasMarkedText(), modifiers == .command else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "a": selectAll(nil)
        case "x": cut(nil)
        case "c": copy(nil)
        case "v": pasteAsPlainText(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        handlingCandidateKey = hasMarkedText()
        defer { handlingCandidateKey = false }
        super.keyDown(with: event)
    }

    override func shouldChangeText(in range: NSRange, replacementString text: String?) -> Bool {
        if !replacingMarkedText, !hasMarkedText(), let text, range.location != NSNotFound {
            let proposed = (string as NSString).replacingCharacters(in: range, with: text)
            guard NumberDraft.normalize(proposed) != nil else { return false }
        }
        return super.shouldChangeText(in: range, replacementString: text)
    }

    override func setMarkedText(_ text: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if !hasMarkedText() { beforeComposition = (string, self.selectedRange()) }
        input?.stopTimer()
        replacingMarkedText = true
        super.setMarkedText(text, selectedRange: selectedRange, replacementRange: replacementRange)
        replacingMarkedText = false
        if !hasMarkedText() { restoreComposition() }
    }

    private func restoreComposition() {
        guard let (prior, range) = beforeComposition else { return }
        beforeComposition = nil
        string = prior
        setSelectedRange(range)
    }

    override func insertText(_ text: Any, replacementRange: NSRange) {
        guard hasMarkedText() else {
            super.insertText(text, replacementRange: replacementRange)
            return
        }
        replacingMarkedText = true
        super.insertText(text, replacementRange: replacementRange)
        replacingMarkedText = false
        finishComposition()
    }

    override func unmarkText() {
        super.unmarkText()
        if !replacingMarkedText { finishComposition() }
    }

    private func finishComposition() {
        guard !hasMarkedText() else { return }
        if NumberDraft.normalize(string) == nil { restoreComposition() }
        beforeComposition = nil
        input?.changed(in: self)
    }

    override func didChangeText() {
        super.didChangeText()
        if !replacingMarkedText && !hasMarkedText() { input?.changed(in: self) }
    }
}

@MainActor
private final class NumberCell: NSTextFieldCell {
    let editor = NumberEditor(frame: .zero)
    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        editor.isFieldEditor = true
        editor.isRichText = false
        editor.input = controlView as? NumberInput
        return editor
    }
}

@MainActor
final class NumberInput: NSTextField, NSTextFieldDelegate {
    private var draft: NumberDraft
    private let unit: String
    private let errorLabel: NSTextField
    private let commit: (Int) -> Void
    private var timer: Task<Void, Never>?

    init(value: Int, range: ClosedRange<Int>, label: String, unit: String,
         errorLabel: NSTextField, commit: @escaping (Int) -> Void) {
        draft = NumberDraft(value: value, range: range)
        self.unit = unit
        self.errorLabel = errorLabel
        self.commit = commit
        super.init(frame: .zero)
        cell = NumberCell(textCell: "")
        isEditable = true
        isBezeled = true
        bezelStyle = .roundedBezel
        usesSingleLineMode = true
        alignment = .right
        font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        stringValue = draft.text
        setAccessibilityLabel("\(label) (\(unit))")
        delegate = self
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        }
        super.viewWillMove(toWindow: newWindow)
        if let newWindow {
            NotificationCenter.default.addObserver(self, selector: #selector(windowBlur),
                                                   name: NSWindow.didResignKeyNotification, object: newWindow)
        }
    }

    @objc private func windowBlur() {
        if let editor = currentEditor() as? NSTextView, !editor.hasMarkedText() { confirm() }
    }

    func reload(_ value: Int) {
        guard value != draft.value else { return }
        stopTimer()
        abortEditing()
        draft.reload(value)
        refresh()
    }

    fileprivate func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    fileprivate func changed(in editor: NSTextView) {
        let edited = draft.edit(editor.string)
        refresh()
        guard edited else { return }
        stopTimer()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            self?.confirm(final: false)
        }
    }

    private func confirm(final: Bool = true) {
        stopTimer()
        if let value = draft.confirm(final: final) { commit(value) }
        refresh()
    }

    private func refresh() {
        if let editor = currentEditor() as? NSTextView {
            if editor.string != draft.text {
                let position = min(editor.selectedRange().location, draft.text.utf16.count)
                editor.string = draft.text
                editor.setSelectedRange(NSRange(location: position, length: 0))
            }
        } else {
            stringValue = draft.text
        }
        let message: String
        switch draft.issue {
        case nil: message = ""
        case .required: message = String(localized: "settings.integer.required", table: "CaptureSettings")
        case .overflow: message = String(localized: "settings.integer.overflow", table: "CaptureSettings")
        case .range:
            let format = String(localized: "settings.integer.range", table: "CaptureSettings")
            message = String(format: format, draft.range.lowerBound, draft.range.upperBound, unit)
        }
        errorLabel.stringValue = message
        setAccessibilityHelp(message.isEmpty ? nil : message)
    }

    func controlTextDidEndEditing(_ notification: Notification) { confirm() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText(), (textView as? NumberEditor)?.handlingCandidateKey != true else { return false }
        switch command {
        case #selector(insertNewline(_:)):
            confirm()
        case #selector(cancelOperation(_:)):
            stopTimer()
            draft.cancel()
            refresh()
            window?.makeFirstResponder(nil)
        case #selector(moveUp(_:)), #selector(moveDown(_:)),
             #selector(moveUpAndModifySelection(_:)), #selector(moveDownAndModifySelection(_:)):
            let up = command == #selector(moveUp(_:)) || command == #selector(moveUpAndModifySelection(_:))
            let shift = command == #selector(moveUpAndModifySelection(_:)) || command == #selector(moveDownAndModifySelection(_:))
            stopTimer()
            if let value = draft.step(by: (up ? 1 : -1) * (shift ? 10 : 1)) { commit(value) }
            refresh()
        default: return false
        }
        return true
    }
}
