import AppKit

@MainActor
final class ShapeStyleControls: NSView {
    private let compact: Bool
    private let change: (ShapeStyle) -> Void
    private let sizeTitle = NSTextField(labelWithString: String(localized: "toolbar.fontSize"))
    private let widthLabel = NSTextField(labelWithString: "")
    var tracking: ((Bool) -> Void)?
    private var textMode = false
    private var mosaicMode = false
    private let slider = ShapeSizeSlider(value: log(4.0), minValue: 0, maxValue: log(9999.0), target: nil, action: nil)
    private let dial = WidthDial()
    private var swatches: [Swatch] = []
    private let names = ["red", "orange", "yellow", "green", "blue", "purple", "black", "white"]
    private var style = ShapeStyle()

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        if compact { return NSSize(width: mosaicMode ? 64 : 166, height: 56) }
        return NSSize(width: mosaicMode ? 260 : 334, height: 34)
    }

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
            dial.tracking = { [weak self] in self?.tracking?($0) }
            dial.change = { [weak self] in self?.setWidth($0) }
            addSubview(dial)
        } else {
            sizeTitle.frame = NSRect(x: 185, y: 9, width: 54, height: 18)
            sizeTitle.font = .systemFont(ofSize: 11)
            sizeTitle.textColor = .white
            sizeTitle.alignment = .center
            addSubview(sizeTitle)
            widthLabel.frame = NSRect(x: 185, y: 9, width: 53, height: 18)
            widthLabel.alignment = .right
            widthLabel.textColor = .white
            widthLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            slider.frame = NSRect(x: 244, y: 6, width: 80, height: 22)
            slider.tracking = { [weak self] in self?.tracking?($0) }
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
        textMode = tool == .text
        if mosaicMode != (tool == .mosaic) {
            mosaicMode = tool == .mosaic
            invalidateIntrinsicContentSize()
        }
        dial.textMode = textMode
        dial.range = mosaicMode ? MosaicSource.sizes : (textMode ? 8...144 : 1...9999)
        sizeTitle.isHidden = !textMode && !mosaicMode
        sizeTitle.frame = mosaicMode ? NSRect(x: 8, y: 9, width: 90, height: 18) : NSRect(x: 185, y: 9, width: 54, height: 18)
        slider.frame = textMode ? NSRect(x: 234, y: 6, width: 55, height: 22) : NSRect(x: 244, y: 6, width: 80, height: 22)
        widthLabel.frame = textMode ? NSRect(x: 281, y: 9, width: 46, height: 18) : NSRect(x: 185, y: 9, width: 53, height: 18)
        dial.toolTip = textMode ? String(localized: "toolbar.fontSize.drag") : String(localized: "shape.width.drag")
        if mosaicMode {
            slider.frame = NSRect(x: 100, y: 6, width: 103, height: 22)
            widthLabel.frame = NSRect(x: 204, y: 9, width: 46, height: 18)
            dial.toolTip = String(localized: "mosaic.size.drag")
        }
        let title = mosaicMode ? String(localized: "mosaic.size")
            : (textMode ? String(localized: "toolbar.fontSize") : String(localized: "shape.width"))
        sizeTitle.stringValue = title
        slider.setAccessibilityLabel(title)
        dial.setAccessibilityLabel(title)
        slider.tracksPixels = mosaicMode
        slider.minValue = mosaicMode ? 4 : (textMode ? 8 : 0)
        slider.maxValue = mosaicMode ? 64 : (textMode ? 144 : log(9999.0))
        slider.setAccessibilityIdentifier("\(tool.rawValue).width")
        dial.setAccessibilityIdentifier("\(tool.rawValue).width")
        for (i, swatch) in swatches.enumerated() {
            swatch.isHidden = mosaicMode
            swatch.setAccessibilityIdentifier("\(tool.rawValue).\(names[i])")
            swatch.chosen = swatch.tag == style.rgb
            swatch.setAccessibilityValue(swatch.chosen ? String(localized: "toolbar.selected") : nil)
        }
        dial.width = style.width
        widthLabel.stringValue = "\(style.width) " + (textMode ? "pt" : "px")
        slider.doubleValue = textMode || mosaicMode ? Double(style.width) : log(Double(style.width))
        slider.setAccessibilityValueDescription(widthLabel.stringValue)
    }

    @objc private func choose(_ button: NSButton) {
        change(ShapeStyle(rgb: button.tag, width: style.width))
    }

    @objc private func slide(_ slider: NSSlider) {
        if textMode || mosaicMode { setWidth(Int(slider.doubleValue.rounded())) }
        else { setWidth(min(9999, max(1, Int(exp(slider.doubleValue).rounded())))) }
    }
    private func setWidth(_ width: Int) { change(ShapeStyle(rgb: style.rgb, width: width)) }

    /// Settings shares the editor's palette without its temporary width slider.
    init(settingsTool tool: String, label: String, select: @escaping (Int) -> Void) {
        compact = false
        change = { style in
            if let index = ShapeStyle.palette.firstIndex(of: style.rgb) { select(index) }
        }
        super.init(frame: CGRect(x: 0, y: 0, width: 172, height: 30))
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 41 / 255, green: 45 / 255, blue: 52 / 255, alpha: 1).cgColor
        layer?.cornerRadius = 15
        for (index, rgb) in ShapeStyle.palette.enumerated() {
            let swatch = Swatch(frame: CGRect(x: 6 + index * 20, y: 5, width: 20, height: 20))
            swatch.tag = rgb
            let name = names[index]
            swatch.title = String(localized: .init("shape.color.\(name)"))
            swatch.toolTip = swatch.title
            swatch.setAccessibilityIdentifier("settings.\(tool).\(name)")
            swatch.setAccessibilityLabel("\(label) · \(swatch.title)")
            swatch.target = self
            swatch.action = #selector(choose(_:))
            swatches.append(swatch)
            addSubview(swatch)
        }
    }

    func showSettingsColor(_ index: Int) {
        for (i, swatch) in swatches.enumerated() {
            swatch.chosen = i == index
            swatch.setAccessibilityValue(swatch.chosen ? String(localized: "toolbar.selected") : nil)
        }
    }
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

private final class ShapeSizeSlider: NSSlider {
    var tracking: ((Bool) -> Void)?
    var tracksPixels = false
    private var knobOffset: CGFloat?

    override func mouseDown(with event: NSEvent) {
        tracking?(true)
        guard tracksPixels, let cell = cell as? NSSliderCell else {
            super.mouseDown(with: event)
            tracking?(false)
            return
        }
        // Keep the native control for keyboard and accessibility. Track
        // pointer events explicitly to deliver integral steps during a drag.
        let knob = cell.knobRect(flipped: isFlipped)
        let point = convert(event.locationInWindow, from: nil)
        knobOffset = knob.contains(point) ? point.x - knob.midX : 0
        if !knob.contains(point) { mouseDragged(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let knobOffset, let cell = cell as? NSSliderCell else { return }
        let width = cell.knobRect(flipped: isFlipped).width
        let x = convert(event.locationInWindow, from: nil).x - knobOffset - width / 2
        let fraction = min(1, max(0, x / max(1, bounds.width - width)))
        let next = (minValue + fraction * (maxValue - minValue)).rounded()
        guard next != doubleValue else { return }
        doubleValue = next
        sendAction(action, to: target)
    }

    override func mouseUp(with event: NSEvent) {
        guard knobOffset != nil else { return }
        mouseDragged(with: event)
        knobOffset = nil
        tracking?(false)
    }
}

private final class WidthDial: NSView {
    var tracking: ((Bool) -> Void)?
    var textMode = false
    var range = 1...9999
    private var units: String { textMode ? "pt" : "px" }
    var width = 4 { didSet { needsDisplay = true; setAccessibilityValue("\(width) \(units)") } }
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

    override func accessibilityPerformIncrement() -> Bool { change?(min(width + 1, range.upperBound)); return true }
    override func accessibilityPerformDecrement() -> Bool { change?(max(width - 1, range.lowerBound)); return true }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { tracking?(true); start = (event.locationInWindow, width) }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let point = event.locationInWindow
        let next = ShapeStyle.draggedWidth(from: start.width, dx: point.x - start.point.x, dy: start.point.y - point.y)
        change?(min(range.upperBound, max(range.lowerBound, next)))
    }
    override func mouseUp(with event: NSEvent) { start = nil; tracking?(false) }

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
            let value = "\(width) \(units)" as NSString
            value.draw(at: CGPoint(x: 64 - value.size(withAttributes: attributes).width, y: 43), withAttributes: attributes)
        }
    }
}
