import AppKit

/// A plain-text editor. The host owns the annotation transaction, including
/// Undo/Redo. Cocoa keeps ownership of text selection and marked input.
@MainActor
final class AnnotationTextView: NSTextView {
    let originalID: UUID?
    let anchor: CGPoint
    var style: ShapeStyle
    var onChange: (() -> Void)?
    var onFinish: (() -> Void)?
    var onHistory: ((ShotToolbarAction) -> Void)?
    var board = NSPasteboard.general
    private let storage = NSTextStorage()
    private var beforeComposition: (String, NSRange)?
    private var cancellingComposition = false
    private(set) var guideFrame = CGRect.zero

    init(draft: PendingText) {
        originalID = draft.originalID
        anchor = draft.origin
        style = draft.style
        let layout = NSLayoutManager()
        let container = NSTextContainer()
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isRichText = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        allowsUndo = false
        drawsBackground = false
        isHorizontallyResizable = false
        isVerticallyResizable = false
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = false
        textContainer?.heightTracksTextView = false
        textContainer?.containerSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        string = draft.content
        setSelectedRange(draft.selection)
        setAccessibilityIdentifier("annotation.input")
        setAccessibilityLabel(String(localized: "toolbar.tool.text"))
    }

    required init?(coder: NSCoder) { nil }

    func place(in guide: CGRect, padding: CGSize, clippedTo viewport: CGRect) {
        let visible = guide.intersection(viewport)
        let clipped = visible.isNull ? .zero : visible
        guard guideFrame != guide || frame != clipped else { return }
        guideFrame = guide
        if textContainerInset != padding { textContainerInset = padding }
        if frame != clipped { frame = clipped }
        invalidateTextContainerOrigin()
        needsDisplay = true
    }

    override var textContainerOrigin: NSPoint {
        guard !guideFrame.isEmpty else { return super.textContainerOrigin }
        // NSTextView rounds fractional insets. Offset the unclipped content
        // origin in flipped view coordinates so recropping cannot shift it.
        return CGPoint(x: textContainerInset.width + guideFrame.minX - frame.minX,
                       y: textContainerInset.height + frame.maxY - guideFrame.maxY)
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        var caret = rect
        caret.size.width = 1
        super.drawInsertionPoint(in: caret, color: color, turnedOn: flag)
    }

    var confirmed: PendingText {
        let (text, selected) = hasMarkedText() ? beforeComposition ?? (string, selectedRange()) : (string, selectedRange())
        return PendingText(originalID: originalID, origin: anchor, content: text, selection: selected, style: style)
    }

    func configure(scale: CGFloat) {
        let pointSize = max(0.1, CGFloat(style.width) * scale)
        guard !hasMarkedText() else { return }
        let color = NSColor(cgColor: style.color) ?? .systemRed
        let selection = selectedRange()
        if font?.pointSize != pointSize { font = .systemFont(ofSize: pointSize) }
        if textColor != color { textColor = color }
        insertionPointColor = color
        if selectedRange() != selection { setSelectedRange(selection) }
    }

    override func didChangeText() {
        super.didChangeText()
        onChange?()
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if !hasMarkedText() { beforeComposition = (self.string, self.selectedRange()) }
        let old = beforeComposition
        let marked = (string as? String) ?? (string as? NSAttributedString)?.string
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        if let old, marked?.isEmpty == true, !hasMarkedText() {
            restoreConfirmed(old.0, selection: old.1)
        }
        onChange?()
    }

    private func restoreConfirmed(_ content: String, selection: NSRange) {
        if string != content { string = content }
        setSelectedRange(selection)
        beforeComposition = nil
    }

    override func unmarkText() {
        super.unmarkText()
        beforeComposition = nil
        onChange?()
    }

    override func cancelOperation(_ sender: Any?) {
        if cancellingComposition || hasMarkedText() { super.cancelOperation(sender) } else { onFinish?() }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let window, window.firstResponder === self, window.attachedSheet == nil else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags == .command || flags == [.command, .shift] else { return super.performKeyEquivalent(with: event) }
        switch event.keyCode {
        case 1: return true // Image saving is a toolbar action while editing.
        case 6:
            if !hasMarkedText() { onHistory?(flags.contains(.shift) ? .redo : .undo) }
            return true
        case 0 where flags == .command:
            selectAll(nil)
            return true
        case 8 where flags == .command, 7 where flags == .command, 9 where flags == .command:
            guard !hasMarkedText() else { return true }
            let range = selectedRange()
            if event.keyCode == 9 {
                if let text = board.string(forType: .string) { insertText(text, replacementRange: range) }
            } else if range.length > 0 {
                board.clearContents()
                if board.setString((string as NSString).substring(with: range), forType: .string), event.keyCode == 7 {
                    insertText("", replacementRange: range)
                }
            }
            return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), performKeyEquivalent(with: event) { return }
        guard event.keyCode == 53 else {
            super.keyDown(with: event)
            return
        }
        guard hasMarkedText() else {
            onFinish?()
            return
        }
        // Let the input method handle candidate navigation first. If Escape
        // cancels the marked string, Cocoa may also remove the text that it
        // replaced. Restore the original confirmed range without committing it.
        let prior = confirmed
        cancellingComposition = true
        super.keyDown(with: event)
        cancellingComposition = false
        guard !hasMarkedText() else { return }
        restoreConfirmed(prior.content, selection: prior.selection)
        onChange?()
    }
}
