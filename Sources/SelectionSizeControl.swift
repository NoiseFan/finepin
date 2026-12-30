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
    private let unit = NSTextField(labelWithString: "px")
    private let fixed = NSTextField(labelWithString: "")
    private var dimensions = CGSize.zero
    private(set) var state = SelectionSize()
    var canEdit: () -> Bool = { true }
    var onCommit: ((SelectionSize.Axis, Int) -> Void)?
    var onFinish: (() -> Void)?
    var isDisabled: Bool { state.frozenPoints != nil }
    var isEditing: Bool { editor != nil }
    private var editor: NSTextView? { (width.currentEditor() ?? height.currentEditor()) as? NSTextView }

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 168, height: 32))
        appearance = NSAppearance(named: .darkAqua)
        for field in [width, height] {
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.alignment = .center
            field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            field.textColor = .white
            field.usesSingleLineMode = true
            field.delegate = self
            field.setAccessibilityIdentifier(field === width ? "selection.width" : "selection.height")
            let label = field === width ? String(localized: "selection.width") : String(localized: "selection.height")
            field.setAccessibilityLabel(label)
            field.toolTip = label
            addSubview(field)
        }
        width.frame = CGRect(x: 4, y: 7, width: 54, height: 18)
        height.frame = CGRect(x: 84, y: 7, width: 54, height: 18)
        lock.frame = CGRect(x: 58, y: 3, width: 26, height: 26)
        lock.isBordered = false
        lock.imagePosition = .imageOnly
        lock.contentTintColor = .white
        lock.target = self
        lock.action = #selector(toggleLock)
        lock.setAccessibilityIdentifier("selection.lock")
        addSubview(lock)
        unit.frame = CGRect(x: 139, y: 7, width: 25, height: 18)
        unit.font = .systemFont(ofSize: 13, weight: .medium)
        unit.textColor = .white.withAlphaComponent(0.85)
        addSubview(unit)
        fixed.frame = bounds.insetBy(dx: 3, dy: 7)
        fixed.alignment = .center
        fixed.font = width.font
        fixed.textColor = .white
        fixed.setAccessibilityIdentifier("selection.fixed")
        fixed.isHidden = true
        addSubview(fixed)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0.09, green: 0.39, blue: 0.82, alpha: 1).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        for field in [width, height] where !isDisabled {
            let editing = field.currentEditor() != nil
            NSColor.white.withAlphaComponent(editing ? 0.23 : 0.10).setFill()
            let path = NSBezierPath(roundedRect: field.frame.insetBy(dx: 0, dy: -3), xRadius: 5, yRadius: 5)
            path.fill()
            if editing {
                (SelectionSize.value(editor?.string ?? "") == nil ? NSColor.systemYellow : .white).setStroke()
                path.stroke()
            }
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
        needsDisplay = true
        if let size = state.frozenPoints {
            func number(_ value: CGFloat) -> String {
                Double(value).formatted(.number.grouping(.never).precision(.fractionLength(0...2)))
            }
            fixed.stringValue = "\(number(size.width)) × \(number(size.height)) pt"
            return
        }
        width.stringValue = String(Int(dimensions.width))
        height.stringValue = String(Int(dimensions.height))
        let locked = state.lockedSize != nil
        lock.toolTip = locked ? String(localized: "selection.unlock") : String(localized: "selection.lock")
        lock.setAccessibilityLabel(lock.toolTip)
        lock.image = NSImage(systemSymbolName: locked ? "lock.fill" : "lock.open", accessibilityDescription: lock.toolTip)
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
        editor.string = String(Int(width.currentEditor() == nil ? dimensions.height : dimensions.width))
        width.abortEditing()
        height.abortEditing()
        refresh()
    }

    func controlTextDidBeginEditing(_ notification: Notification) { needsDisplay = true }
    func controlTextDidChange(_ notification: Notification) { needsDisplay = true }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, !isDisabled else { return }
        if let value = SelectionSize.value(field.stringValue), value != Int(field === width ? dimensions.width : dimensions.height) {
            onCommit?(field === width ? .width : .height, value)
        }
        refresh()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        let tab = commandSelector == #selector(insertTab(_:)) || commandSelector == #selector(insertBacktab(_:))
        if commandSelector == #selector(cancelOperation(_:)) {
            discardEditing()
            onFinish?()
            return true
        }
        guard tab || commandSelector == #selector(insertNewline(_:)) else { return false }
        guard SelectionSize.value(textView.string) != nil else {
            textView.selectAll(nil)
            NSAccessibility.post(element: control, notification: .announcementRequested,
                                 userInfo: [.announcement: String(localized: "selection.invalid"), .priority: NSAccessibilityPriorityLevel.high.rawValue])
            return true
        }
        if tab { (control === width ? height : width).selectText(nil) } else { onFinish?() }
        return true
    }
}
