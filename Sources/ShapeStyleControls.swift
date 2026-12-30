import AppKit

@MainActor
final class ShapeStyleControls: NSView {
    private let compact: Bool
    private let change: (ShapeStyle) -> Void
    private let widthLabel = NSTextField(labelWithString: "")
    private let slider = NSSlider(value: log(4.0), minValue: 0, maxValue: log(9999.0), target: nil, action: nil)
    private let dial = WidthDial()
    private var swatches: [Swatch] = []
    private let names = ["red", "orange", "yellow", "green", "blue", "purple", "black", "white"]
    private var style = ShapeStyle()

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { compact ? NSSize(width: 166, height: 56) : NSSize(width: 334, height: 34) }

    init(compact: Bool, change: @escaping (ShapeStyle) -> Void) {
        self.compact = compact
        self.change = change
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 41 / 255, green: 45 / 255, blue: 52 / 255, alpha: 1).cgColor
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.13).cgColor
        for (i, rgb) in ShapeStyle.palette.enumerated() {
            let button = Swatch()
            let name = String(localized: .init("shape.color.\(names[i])"))
            button.title = name
            button.toolTip = name
            button.setAccessibilityLabel(name)
            button.tag = rgb
            button.target = self
            button.action = #selector(choose(_:))
            button.frame = NSRect(x: compact ? 67 + (i % 4) * 22 : 6 + i * 22,
                                  y: compact ? 6 + (i / 4) * 22 : 6, width: 22, height: 22)
            addSubview(button)
            swatches.append(button)
        }
        if compact {
            dial.frame = NSRect(x: 0, y: 0, width: 64, height: 56)
            dial.change = { [weak self] in self?.setWidth($0) }
            addSubview(dial)
        } else {
            widthLabel.frame = NSRect(x: 185, y: 9, width: 53, height: 18)
            widthLabel.alignment = .right
            widthLabel.textColor = .white
            widthLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            slider.frame = NSRect(x: 244, y: 6, width: 80, height: 22)
            slider.target = self
            slider.action = #selector(slide(_:))
            slider.setAccessibilityLabel(String(localized: "shape.width"))
            addSubview(widthLabel)
            addSubview(slider)
        }
        update(style)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    func update(_ style: ShapeStyle, tool: AnnotationHandoff.Tool = .rectangle) {
        self.style = style
        slider.setAccessibilityIdentifier("\(tool.rawValue).width")
        dial.setAccessibilityIdentifier("\(tool.rawValue).width")
        for (i, swatch) in swatches.enumerated() {
            swatch.setAccessibilityIdentifier("\(tool.rawValue).\(names[i])")
            swatch.chosen = swatch.tag == style.rgb
            swatch.setAccessibilityValue(swatch.chosen ? String(localized: "toolbar.selected") : nil)
        }
        dial.width = style.width
        widthLabel.stringValue = "\(style.width) px"
        slider.doubleValue = log(Double(style.width))
        slider.setAccessibilityValueDescription(widthLabel.stringValue)
    }

    @objc private func choose(_ button: NSButton) {
        change(ShapeStyle(rgb: button.tag, width: style.width))
    }

    @objc private func slide(_ slider: NSSlider) {
        setWidth(min(9999, max(1, Int(exp(slider.doubleValue).rounded()))))
    }
    private func setWidth(_ width: Int) { change(ShapeStyle(rgb: style.rgb, width: width)) }
}

private final class Swatch: NSButton {
    var chosen = false { didSet { needsDisplay = true } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let outer = NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2))
        NSColor.white.withAlphaComponent(chosen ? 1 : 0.3).setFill()
        outer.fill()
        let gap: CGFloat = chosen ? 4 : 2.5
        if chosen {
            NSColor.black.setFill()
            NSBezierPath(ovalIn: bounds.insetBy(dx: 3.5, dy: 3.5)).fill()
        }
        NSColor(cgColor: ShapeStyle(rgb: tag).color)?.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: gap, dy: gap)).fill()
    }
}

private final class WidthDial: NSView {
    var width = 4 { didSet { needsDisplay = true; setAccessibilityValue("\(width) px") } }
    var change: ((Int) -> Void)?
    private var start: (point: CGPoint, width: Int)?
    private var hovered = false { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = String(localized: "shape.width.drag")
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(String(localized: "shape.width"))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityPerformIncrement() -> Bool { change?(min(width + 1, 9999)); return true }
    override func accessibilityPerformDecrement() -> Bool { change?(max(width - 1, 1)); return true }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { start = (event.locationInWindow, width) }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let point = event.locationInWindow
        change?(ShapeStyle.draggedWidth(from: start.width, dx: point.x - start.point.x, dy: start.point.y - point.y))
    }
    override func mouseUp(with event: NSEvent) { start = nil }

    override func draw(_ dirtyRect: NSRect) {
        let ring = NSRect(x: 16, y: 10, width: 28, height: 28)
        NSColor.white.withAlphaComponent(0.75).setStroke()
        NSBezierPath(ovalIn: ring).stroke()
        let inset = max(0.5 + 1 / (window?.backingScaleFactor ?? 1), (28 - CGFloat(width)) / 2)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: ring.insetBy(dx: inset, dy: inset)).fill()
        if hovered {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.white
            ]
            for (arrow, x, y) in [("‹", 8, 17), ("›", 47, 17), ("⌃", 26, 0), ("⌄", 26, 34)] {
                (arrow as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attributes)
            }
            let value = "\(width) px" as NSString
            value.draw(at: CGPoint(x: 64 - value.size(withAttributes: attributes).width, y: 43), withAttributes: attributes)
        }
    }
}
