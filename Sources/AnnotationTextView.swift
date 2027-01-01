import AppKit

/// A plain-text editor. The host owns the annotation transaction, including
/// Undo/Redo. Cocoa keeps ownership of text selection and marked input.
@MainActor
final class AnnotationTextView: NSTextView {
    let originalID: UUID?
    let anchor: CGPoint
    let isStep: Bool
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
        isStep = draft.isStep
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
        if isStep {
            setAccessibilityIdentifier("step.comment")
            setAccessibilityLabel(String(localized: "step.comment"))
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = 17
            paragraph.maximumLineHeight = 17
            defaultParagraphStyle = paragraph
            font = .systemFont(ofSize: 12)
            textColor = NSColor(srgbRed: 246/255, green: 247/255, blue: 249/255, alpha: 1)
            insertionPointColor = .systemBlue
            storage.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: storage.length))
            typingAttributes[.paragraphStyle] = paragraph
        }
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
        return PendingText(originalID: originalID, origin: anchor, content: text, selection: selected, style: style, isStep: isStep)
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
        // NSTextView can dispatch Escape here without implementing cancelOperation:
        // itself. A command during keyDown must never finish the annotation.
        guard hasMarkedText() else {
            if !cancellingComposition { onFinish?() }
            return
        }
        let prior = confirmed
        super.unmarkText()
        // The enclosing keyDown restores its own snapshot after the IME returns.
        guard !cancellingComposition else { return }
        restoreConfirmed(prior.content, selection: prior.selection)
        onChange?()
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

/// This overlay stays in view points. Only the badge follows image zoom.
@MainActor
final class StepBubble: NSView {
    private let input: AnnotationTextView
    private let scroll = NSScrollView()
    private var onRight = true
    private var tip: CGFloat = 14

    init(input: AnnotationTextView) {
        self.input = input
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.documentView = input
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { nil }

    func position(around step: StepAnnotation, viewport: EditorViewport, visible: CGRect) {
        guard let layout = input.layoutManager, let container = input.textContainer else { return }
        let badge = step.bounds
        let left = viewport.frame.minX + badge.minX * viewport.scale - 9
        let right = viewport.frame.minX + badge.maxX * viewport.scale + 9
        let y = viewport.frame.maxY - step.center.y * viewport.scale
        let rightRoom = visible.maxX - right
        let leftRoom = left - visible.minX
        onRight = rightRoom >= 216 || (leftRoom < 216 && rightRoom >= leftRoom)
        // On a crop narrower than the badge, use the available space over it.
        let width = min(visible.width, 216, max(56, onRight ? rightRoom : leftRoom))
        let inset = min(15, width / 4)
        let textWidth = max(1, width - 2 * inset + 1)
        if container.containerSize.width != textWidth {
            container.containerSize = CGSize(width: textWidth, height: CGFloat.greatestFiniteMagnitude)
        }
        layout.ensureLayout(for: container)
        let lines = max(17, layout.usedRect(for: container).height, layout.extraLineFragmentRect.maxY)
        let height = min(visible.height, ceil(lines) + 11)
        let x = max(visible.minX, min(onRight ? right : left - width, visible.maxX - width))
        let bottom = max(visible.minY, min(y + 14, visible.maxY) - height)
        frame = CGRect(x: x, y: bottom, width: width, height: height)
        tip = min(height - 8, max(8, y - bottom))
        scroll.frame = CGRect(x: onRight ? inset : inset - 1, y: 6, width: textWidth, height: max(1, height - 11))
        input.frame = CGRect(x: 0, y: 0, width: textWidth, height: ceil(lines))
        input.scrollRangeToVisible(input.selectedRange())
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = CGRect(x: onRight ? 6 : 1, y: 0.5, width: max(1, bounds.width - 7), height: max(1, bounds.height - 1))
        let body = CGPath(roundedRect: rect, cornerWidth: 5, cornerHeight: 5, transform: nil)
        let x = onRight ? rect.minX + 1 : rect.maxX - 1
        let tail = CGMutablePath()
        tail.move(to: CGPoint(x: x, y: tip - 5))
        tail.addLine(to: CGPoint(x: onRight ? 0.5 : bounds.maxX - 0.5, y: tip))
        tail.addLine(to: CGPoint(x: x, y: tip + 5))
        tail.closeSubpath()
        context.addPath(body.union(tail))
        context.setFillColor(CGColor(srgbRed: 24/255, green: 25/255, blue: 27/255, alpha: 0.91))
        context.setStrokeColor(CGColor(srgbRed: 244/255, green: 246/255, blue: 1, alpha: 0.12))
        context.setLineWidth(1)
        context.drawPath(using: .fillStroke)
    }
}
