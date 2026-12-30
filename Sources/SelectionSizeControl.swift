import AppKit

@MainActor
private final class SelectionSizeField: NSTextField {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let control = superview as? SelectionSizeControl, control.canEdit() else { return }
        if currentEditor() == nil { selectText(nil) } else { super.mouseDown(with: event) }
    }
}

@MainActor
final class SelectionSizeControl: NSView, NSTextFieldDelegate {
    private let width = SelectionSizeField()
    private let height = SelectionSizeField()
    private let lock = NSButton()
    private let lockedIcon = ShotIcons.load(named: "AspectRatioLock")
    private let unlockedIcon = ShotIcons.load(named: "AspectRatioUnlock")
    private let unit = NSTextField(labelWithString: "pt")
    private let fixed = NSTextField(labelWithString: "")
    private var dimensions = CGSize.zero
    private(set) var state = SelectionSize()
    var canEdit: () -> Bool = { true }
    var onCommit: ((SelectionSize.Axis, CGFloat) -> Void)?
    var onFinish: (() -> Void)?
    var isDisabled: Bool { state.frozenPoints != nil }
    var isEditing: Bool { editor != nil }
    private var editor: NSTextView? { (width.currentEditor() ?? height.currentEditor()) as? NSTextView }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 128, height: 25))
        appearance = NSAppearance(named: .darkAqua)
        for field in [width, height] {
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.alignment = .center
            field.font = .systemFont(ofSize: 14, weight: .semibold)
            field.textColor = .white
            field.usesSingleLineMode = true
            field.delegate = self
            field.setAccessibilityIdentifier(field === width ? "selection.width" : "selection.height")
            let label = field === width ? String(localized: "selection.width") : String(localized: "selection.height")
            field.setAccessibilityLabel(label)
            field.toolTip = label
            addSubview(field)
        }
        lock.isBordered = false
        lock.imagePosition = .imageOnly
        lock.imageScaling = .scaleNone
        lockedIcon?.size = CGSize(width: 12, height: 12)
        unlockedIcon?.size = CGSize(width: 12, height: 12)
        lock.contentTintColor = .white
        lock.target = self
        lock.action = #selector(toggleLock)
        lock.setAccessibilityIdentifier("selection.lock")
        addSubview(lock)
        unit.font = width.font
        unit.textColor = .white
        unit.alignment = .center
        addSubview(unit)
        fixed.alignment = .center
        fixed.font = width.font
        fixed.textColor = .white
        fixed.setAccessibilityIdentifier("selection.fixed")
        fixed.isHidden = true
        addSubview(fixed)
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0, green: 107 / 255, blue: 1, alpha: 1).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
        for field in [width, height] where field.currentEditor() != nil && !isDisabled {
            NSColor.white.withAlphaComponent(0.23).setFill()
            let path = NSBezierPath(roundedRect: field.frame.insetBy(dx: 0, dy: -2), xRadius: 3, yRadius: 3)
            path.fill()
            (SelectionSize.pointValue(editor?.string ?? "") == nil ? NSColor.systemYellow : .white).setStroke()
            path.stroke()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return isDisabled || hit === unit ? self : hit
    }

    private static let outlineColor = NSColor(srgbRed: 0, green: 119 / 255, blue: 246 / 255, alpha: 1).cgColor

    func drawOutline(in rect: CGRect, context: CGContext) {
        guard !rect.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(Self.outlineColor)
        context.setLineJoin(.miter)
        context.stroke(rect, width: 1)
    }

    // Visual corners scale independently on each axis. All eight resize
    // targets, including the four unmarked midpoints, stay in SelectionSize.
    func drawHandles(in rect: CGRect, context: CGContext, obscured: (CGPoint) -> Bool = { _ in false }) {
        guard !isDisabled, !rect.isEmpty else { return }
        let horizontal = min(25, rect.width / 2)
        let vertical = min(25, rect.height / 2)
        let corners = CGMutablePath()
        for x in [rect.minX, rect.maxX] {
            for y in [rect.minY, rect.maxY] {
                let corner = CGPoint(x: x, y: y)
                if obscured(corner) { continue }
                corners.move(to: CGPoint(x: x == rect.minX ? x + horizontal : x - horizontal, y: y))
                corners.addLine(to: corner)
                corners.addLine(to: CGPoint(x: x, y: y == rect.minY ? y + vertical : y - vertical))
            }
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(Self.outlineColor)
        context.setLineWidth(4)
        context.setLineCap(.butt)
        context.setLineJoin(.miter)
        context.addPath(corners)
        context.strokePath()
    }

    // Swallow clicks in the static label and gaps instead of starting a drag.
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    func show(_ size: CGSize, newSelection: Bool) {
        guard !isDisabled else { return }
        if newSelection { state = SelectionSize() }
        dimensions = size
        refresh()
    }

    func setFrozenPoints(_ points: CGSize?) {
        if points != nil { discardEditing() }
        state.setFrozenPoints(points)
        for field in [width, height] {
            field.isHidden = isDisabled
            field.isEnabled = !isDisabled
            field.isEditable = !isDisabled
            field.isSelectable = !isDisabled
        }
        lock.isHidden = isDisabled
        lock.isEnabled = !isDisabled
        unit.isHidden = isDisabled
        fixed.isHidden = !isDisabled
        refresh()
    }

    private func refresh() {
        let size = state.frozenPoints ?? dimensions
        let w = SelectionSize.pointText(size.width)
        let h = SelectionSize.pointText(size.height)
        let font = width.font!
        func extent(_ text: String) -> CGFloat {
            max(28, ceil((text as NSString).size(withAttributes: [.font: font]).width))
        }
        let left = extent(w), right = extent(h)
        let next = CGSize(width: 72 + left + right, height: 25)
        if frame.size != next {
            setFrameSize(next)
            superview?.needsLayout = true
        }
        width.frame = CGRect(x: 9, y: 4, width: left + 4, height: 17)
        lock.frame = CGRect(x: width.frame.maxX, y: 0, width: 22, height: 25)
        height.frame = CGRect(x: lock.frame.maxX, y: 4, width: right + 4, height: 17)
        unit.frame = CGRect(x: height.frame.maxX + 5, y: 4, width: 19, height: 17)
        fixed.frame = bounds.insetBy(dx: 5, dy: 4)
        needsDisplay = true
        if isDisabled {
            let label = "\(w) × \(h) pt"
            let alignment = NSMutableParagraphStyle()
            alignment.alignment = .center
            let text = NSMutableAttributedString(string: label, attributes: [.font: font, .foregroundColor: NSColor.white,
                                                                           .paragraphStyle: alignment])
            for (index, character) in label.enumerated() where character == " " {
                text.addAttribute(.kern, value: 5, range: NSRange(location: index, length: 1))
            }
            fixed.attributedStringValue = text
            fixed.setAccessibilityLabel(label)
            return
        }
        width.stringValue = w
        height.stringValue = h
        let locked = state.lockedSize != nil
        lock.toolTip = locked ? String(localized: "selection.unlock") : String(localized: "selection.lock")
        lock.setAccessibilityLabel(lock.toolTip)
        lock.image = locked ? lockedIcon : unlockedIcon
    }

    @objc func toggleLock() {
        guard !isDisabled, canEdit() else { return }
        if isEditing { onFinish?() }
        state.toggleLock(for: dimensions)
        refresh()
    }

    func discardEditing() {
        guard let editor else { return }
        // Even if AppKit sends a final end-editing notification, the draft
        // must not be applied when Escape cancels a valid number.
        editor.string = SelectionSize.pointText(width.currentEditor() == nil ? dimensions.height : dimensions.width)
        width.abortEditing()
        height.abortEditing()
        refresh()
    }

    func controlTextDidBeginEditing(_ notification: Notification) { needsDisplay = true }
    func controlTextDidChange(_ notification: Notification) { needsDisplay = true }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, !isDisabled else { return }
        let original = field === width ? dimensions.width : dimensions.height
        if let value = SelectionSize.changedPoints(field.stringValue, from: original) {
            onCommit?(field === width ? .width : .height, value)
        }
        refresh()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        let tab = commandSelector == #selector(insertTab(_:)) || commandSelector == #selector(insertBacktab(_:))
        if commandSelector == #selector(cancelOperation(_:)) {
            textView.string = SelectionSize.pointText(control === width ? dimensions.width : dimensions.height)
            discardEditing()
            onFinish?()
            return true
        }
        guard tab || commandSelector == #selector(insertNewline(_:)) else { return false }
        guard SelectionSize.pointValue(textView.string) != nil else {
            textView.selectAll(nil)
            NSAccessibility.post(element: control, notification: .announcementRequested,
                                 userInfo: [.announcement: String(localized: "selection.invalid"), .priority: NSAccessibilityPriorityLevel.high.rawValue])
            return true
        }
        if tab { (control === width ? height : width).selectText(nil) } else { onFinish?() }
        return true
    }
}
