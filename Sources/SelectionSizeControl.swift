import AppKit

@MainActor
private final class SelectionSizeCell: NSTextFieldCell {
    // Restore the original text slot inside the one-point clipping margins.
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        super.drawingRect(forBounds: rect.insetBy(dx: -1, dy: 0))
    }

    // Only this field editor needs the compact padding.
    private let editor = NSTextView(frame: .zero)

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        editor.isFieldEditor = true
        editor.isRichText = false
        editor.textContainer?.lineFragmentPadding = 1
        return editor
    }
}

@MainActor
private final class SelectionSizeField: NSTextField {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard isEditable, let control = superview as? SelectionSizeControl, control.canEdit() else { return }
        // AppKit can install the editor between hit testing and this first mouseDown.
        // Subsequent clicks hit the editor itself and place the caret normally.
        selectText(nil)
    }
}

@MainActor
private final class SelectionLockButton: NSButton {
    // Draw the vector into the same 12 pt slot even on a 1x display. The
    // standard button cell would snap its half-point origin to a whole point.
    static func drawIcon(_ icon: NSImage?, in frame: CGRect, fallback: String, highlighted: Bool = false) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let slot = CGRect(x: frame.midX - 6, y: frame.midY - 6, width: 12, height: 12)
        context.saveGState()
        defer { context.restoreGState() }
        if NSGraphicsContext.current?.isFlipped == true {
            context.translateBy(x: 0, y: frame.midY * 2)
            context.scaleBy(x: 1, y: -1)
        }
        context.clip(to: slot)
        if highlighted { context.setAlpha(0.65) }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        if icon?.representations.first?.draw(in: slot) != true {
            NSImage(systemSymbolName: fallback, accessibilityDescription: nil)?.draw(in: slot)
        }
        context.setBlendMode(.sourceIn)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(slot)
        context.endTransparencyLayer()
    }

    override func draw(_ dirtyRect: NSRect) {
        Self.drawIcon(image, in: bounds, fallback: state == .on ? "lock" : "lock.open", highlighted: isHighlighted)
    }
}

@MainActor
final class SelectionSizeControl: NSView, NSTextFieldDelegate {
    private let width = SelectionSizeField()
    private let height = SelectionSizeField()
    private let lock = SelectionLockButton()
    private let lockedIcon = ShotIcons.load(named: "AspectRatioLock")
    private let unlockedIcon = ShotIcons.load(named: "AspectRatioUnlock")
    private let unit = NSTextField(labelWithString: "pt")
    private let separator = ShotIcons.load(named: "Close")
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
            field.cell = SelectionSizeCell(textCell: "")
            field.isEditable = true
            field.isBordered = false
            field.clipsToBounds = true
            field.drawsBackground = false
            field.focusRingType = .none
            field.alignment = .center
            field.font = .systemFont(ofSize: 14, weight: .semibold)
            field.textColor = .white
            field.usesSingleLineMode = true
            // Single-line mode alone still lets AppKit wrap the field editor.
            field.cell?.isScrollable = true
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
        lock.target = self
        lock.action = #selector(toggleLock)
        lock.setAccessibilityIdentifier("selection.lock")
        addSubview(lock)
        unit.font = width.font
        unit.textColor = .white
        unit.alignment = .center
        addSubview(unit)
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0, green: 107 / 255, blue: 1, alpha: 1).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
        if isDisabled {
            SelectionLockButton.drawIcon(separator, in: lock.frame, fallback: "multiply")
        }
        for field in [width, height] where field.currentEditor() != nil && !isDisabled {
            NSColor.white.withAlphaComponent(0.23).setFill()
            let path = NSBezierPath(roundedRect: field.frame.insetBy(dx: -1, dy: -2), xRadius: 3, yRadius: 3)
            path.fill()
            (SelectionSize.pointValue(editor?.string ?? "") == nil ? NSColor.systemYellow : .white).setStroke()
            path.stroke()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if isDisabled || hit === unit { return self }
        guard hit === self else { return hit }

        // Clipping removes one point on each side, but the entire original
        // slot must still activate the field or position its existing caret.
        let local = convert(point, from: superview)
        for field in [width, height] where field.frame.insetBy(dx: -1, dy: 0).contains(local) {
            if let editor = field.currentEditor() { return editor }
            return field
        }
        return self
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
            field.isEnabled = !isDisabled
            field.isEditable = !isDisabled
            field.isSelectable = !isDisabled
            field.setAccessibilityElement(!isDisabled)
            field.toolTip = isDisabled ? nil : field.accessibilityLabel()
        }
        lock.isHidden = isDisabled
        lock.isEnabled = !isDisabled
        lock.setAccessibilityElement(!isDisabled)
        unit.setAccessibilityElement(!isDisabled)
        setAccessibilityElement(isDisabled)
        setAccessibilityRole(isDisabled ? .staticText : .group)
        setAccessibilityIdentifier(isDisabled ? "selection.fixed" : nil)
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
        // Leave the focus stroke outside each clipping field. Keep the lock and unit in place.
        let widthSlot = CGRect(x: 9, y: 4, width: left + 4, height: 17)
        lock.frame = CGRect(x: widthSlot.maxX, y: 0, width: 22, height: 25)
        let heightSlot = CGRect(x: lock.frame.maxX, y: 4, width: right + 4, height: 17)
        width.frame = widthSlot.insetBy(dx: 1, dy: 0)
        height.frame = heightSlot.insetBy(dx: 1, dy: 0)
        unit.frame = CGRect(x: heightSlot.maxX + 5, y: 4, width: 19, height: 17)
        needsDisplay = true
        width.stringValue = w
        height.stringValue = h
        let label = isDisabled ? "\(w) × \(h) pt" : nil
        setAccessibilityLabel(label)
        setAccessibilityValue(label)
        guard !isDisabled else { return }
        let locked = state.lockedSize != nil
        lock.toolTip = locked ? String(localized: "selection.unlock") : String(localized: "selection.lock")
        lock.setAccessibilityLabel(lock.toolTip)
        lock.state = locked ? .on : .off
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
        guard let field = notification.object as? NSTextField else { return }
        // A late field-editor notification must not replace frozen text.
        guard !isDisabled else { refresh(); return }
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
