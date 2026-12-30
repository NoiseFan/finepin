import AppKit

@MainActor
final class PinButton: NSButton {
    enum Role { case create, close, edit }
    private let role: Role
    private static let normal = NSColor(srgbRed: 228 / 255, green: 232 / 255, blue: 238 / 255, alpha: 1)
    private static let active = NSColor(srgbRed: 0, green: 142 / 255, blue: 247 / 255, alpha: 1)

    static func liveNotice() -> NSTextField {
        let field = NSTextField(labelWithString: String(localized: "pin.live.help"))
        field.font = .systemFont(ofSize: 12, weight: .medium)
        field.textColor = .white
        field.drawsBackground = true
        field.backgroundColor = NSColor(white: 0.1, alpha: 0.93)
        field.alignment = .center
        field.setAccessibilityIdentifier("pin.notice")
        return field
    }

    init(_ role: Role, target: AnyObject, action: Selector) {
        self.role = role
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        let label = switch role {
        case .create: String(localized: "pin.create")
        case .close: String(localized: "pin.close")
        case .edit: String(localized: "pin.edit")
        }
        self.target = target
        self.action = action
        isBordered = false
        title = ""
        let side: CGFloat = role == .create ? 24 : 26
        image = ShotIcons.load(named: role == .close ? "Close" : "Pin")
        image?.size = CGSize(width: side, height: side)
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        if role == .create {
            contentTintColor = Self.normal
            // The pressed glyph already has its own tint. AppKit's default
            // highlight would add a second color treatment.
            (cell as? NSButtonCell)?.highlightsBy = []
        } else {
            contentTintColor = role == .close ? .systemRed : .systemBlue
        }
        toolTip = label
        setAccessibilityLabel(label)
        setAccessibilityIdentifier("pin.\(role)")
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        if role == .create {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
            shadow.shadowOffset = CGSize(width: 0, height: -1)
            shadow.shadowBlurRadius = 3
            shadow.set()
            NSColor(white: 59 / 255, alpha: 1).setFill()
            NSBezierPath(ovalIn: bounds).fill()
            NSGraphicsContext.restoreGraphicsState()
            NSColor.black.withAlphaComponent(0.74).setStroke()
            ring.stroke()
            let tint = isHighlighted ? Self.active : Self.normal
            if contentTintColor != tint { contentTintColor = tint }
            super.draw(dirtyRect)
            return
        }
        NSColor(white: isHighlighted ? 0.33 : 0.17, alpha: 0.98).setFill()
        ring.fill()
        NSColor(white: 0.02, alpha: 0.8).setStroke()
        ring.stroke()
        super.draw(dirtyRect)
    }
}

@MainActor
@objc protocol PinControlActions: AnyObject {
    func closePin()
    func editPin()
    func setHovered(_ value: Bool)
    func checkHoverAfterExit()
}

@MainActor
final class PinControls: NSView {
    let close: PinButton
    let edit: PinButton
    private let zoom = NSTextField(labelWithString: "100%")
    weak var owner: (any PinControlActions)?
    private var detached = false
    private var tracking: NSTrackingArea?

    init(owner: any PinControlActions) {
        self.owner = owner
        close = PinButton(.close, target: owner, action: #selector(PinControlActions.closePin))
        edit = PinButton(.edit, target: owner, action: #selector(PinControlActions.editPin))
        super.init(frame: .zero)
        zoom.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        zoom.textColor = .white
        zoom.alignment = .center
        zoom.wantsLayer = true
        zoom.layer?.backgroundColor = NSColor(white: 0.16, alpha: 0.96).cgColor
        zoom.layer?.cornerRadius = 8
        zoom.layer?.borderWidth = 1
        zoom.layer?.borderColor = NSColor.black.withAlphaComponent(0.8).cgColor
        zoom.setAccessibilityIdentifier("pin.zoom")
        for view in [close, edit, zoom] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func arrange(percent: Int, detached: Bool) {
        self.detached = detached
        let compact = bounds.width < 84 || bounds.height < 84
        let inset: CGFloat = detached ? 4 : (compact ? 2 : 10)
        let top = bounds.maxY - 32 - (compact || detached ? 4 : 10)
        close.frame.origin = CGPoint(x: inset, y: top)
        edit.frame.origin = CGPoint(x: bounds.maxX - 32 - inset, y: top)
        zoom.stringValue = "\(percent)%"
        let width = min(bounds.width - 4, max(52, zoom.intrinsicContentSize.width + 8))
        zoom.frame = CGRect(x: bounds.midX - width / 2, y: detached ? 9 : (compact ? 4 : 10), width: width, height: 22)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), alphaValue > 0.05 else { return nil }
        if hit === self || hit === zoom { return detached ? self : nil }
        return hit
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { owner?.setHovered(true) }
    override func mouseExited(with event: NSEvent) { owner?.checkHoverAfterExit() }
}
