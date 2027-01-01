import AppKit

@MainActor
final class ShapeStyleControls: NSView {
    private let compact: Bool
    private var editorRow = false
    private var showingValue = false
    private let change: (ShapeStyle) -> Void
    private let sizeTitle = NSTextField(labelWithString: String(localized: "toolbar.fontSize"))
    private let widthLabel = NSTextField(labelWithString: "")
    var tracking: ((Bool) -> Void)?
    private var stepNumber: Int?
    private var textMode = false
    private var mosaicMode = false
    private var highlightMode = false
    private let slider = ShapeSizeSlider(value: log(4.0), minValue: 0, maxValue: log(9999.0), target: nil, action: nil)
    private let dial = WidthDial()
    private let hint = StyleHint()
    var onHintFrameChange: ((CGRect?) -> Void)?
    var visibleHintFrame: CGRect? { hint.superview == nil ? nil : hint.frame }
    private var visibleArea: CGRect?
    private var toolbarFrame = CGRect.zero
    private var pointsDown = false
    private var tipX: CGFloat = 0
    private var hoveredColor: Swatch?
    private var dialCenter: CGFloat { mosaicMode ? 23 : 28.5 }
    // The anchored capsule extends 4 pt past the palette on the right.
    // Both orientations keep the intrinsic content flush with its left edge.
    private var bodySize: CGSize {
        var size = intrinsicContentSize
        if visibleArea != nil && !mosaicMode { size.width += 4 }
        return size
    }
    private var preferredTipX: CGFloat { mosaicMode ? 23 : (pointsDown ? 28 : 25) }
    private var bodyY: CGFloat { visibleArea != nil && !pointsDown ? 6 : 0 }
    private var swatches: [Swatch] = []
    private let currentColor = CurrentColor()
    private var extraWidth: CGFloat { currentColor.isHidden ? 0 : 22 }
    private let names = ["red", "orange", "yellow", "green", "blue", "purple", "black", "white"]
    private var style = ShapeStyle()

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        if compact { return NSSize(width: mosaicMode ? 46 : 156 + extraWidth, height: 46) }
        if stepNumber != nil { return NSSize(width: 188, height: 34) }
        return NSSize(width: mosaicMode ? 260 : 334 + extraWidth, height: 34)
    }

    init(compact: Bool, change: @escaping (ShapeStyle) -> Void) {
        self.compact = compact
        self.change = change
        super.init(frame: .zero)
        wantsLayer = true
        if compact {
            layer?.masksToBounds = false
            layer?.shadowOpacity = 0.4
            layer?.shadowRadius = 5
            layer?.shadowOffset = CGSize(width: 0, height: -3)
        } else {
            layer?.backgroundColor = NSColor(srgbRed: 41 / 255, green: 45 / 255, blue: 52 / 255, alpha: 1).cgColor
            layer?.cornerRadius = 12
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.white.withAlphaComponent(0.13).cgColor
        }
        for (i, rgb) in ShapeStyle.palette.enumerated() {
            let button = Swatch()
            let name = String(localized: .init("shape.color.\(names[i])"))
            button.title = name
            if compact {
                button.setAccessibilityHelp(name)
                button.onHover = { [weak self] swatch in
                    guard let self, !dial.dragging else { return }
                    hoveredColor = swatch
                    updateHint()
                }
            } else {
                button.toolTip = name
            }
            button.setAccessibilityLabel(name)
            button.tag = rgb
            button.target = self
            button.action = #selector(choose(_:))
            if !compact { button.frame = NSRect(x: 6 + i * 22, y: 6, width: 22, height: 22) }
            addSubview(button)
            swatches.append(button)
        }
        currentColor.isHidden = true
        addSubview(currentColor)
        if compact {
            dial.tracking = { [weak self] in self?.tracking?($0) }
            dial.change = { [weak self] in self?.setWidth($0) }
            dial.feedback = { [weak self] in
                self?.hoveredColor = nil
                self?.needsDisplay = true
                self?.updateHint()
            }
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

    /// Use the same native slider, color actions and accessibility values
    /// as the pin editor, without the floating panel surrounding them.
    func useEditorRow() {
        editorRow = true
        layer?.backgroundColor = nil
        layer?.borderWidth = 0
        sizeTitle.font = .systemFont(ofSize: 14, weight: .medium)
        sizeTitle.textColor = NSColor(srgbRed: 216 / 255, green: 218 / 255, blue: 217 / 255, alpha: 1)
        sizeTitle.alignment = .left
        widthLabel.alignment = .left
        slider.tracking = { [weak self] in self?.trackEditorSlider($0) }
        for swatch in swatches { swatch.editorRow = true }
        sizeTitle.stringValue = String(localized: "editor.width")
        layoutEditorRow()
    }

    override func layout() {
        super.layout()
        if editorRow { layoutEditorRow() }
    }

    func trackEditorSlider(_ active: Bool) {
        showingValue = active
        tracking?(active)
        layoutEditorRow()
    }

    private func layoutEditorRow() {
        if textMode || mosaicMode {
            let colors: [NSView] = (swatches + [currentColor]).filter { !$0.isHidden }
            let row = EditorSizeRow(width: bounds.width, colorCount: colors.count,
                                    titleWidth: sizeTitle.intrinsicContentSize.width)
            for (view, frame) in zip(colors, row.swatches) { view.frame = frame }
            sizeTitle.isHidden = false
            widthLabel.isHidden = false
            sizeTitle.frame = row.title
            slider.frame = row.slider
            widthLabel.frame = row.value
            return
        }
        var x: CGFloat = 0
        for swatch in swatches where !swatch.isHidden {
            swatch.frame = CGRect(x: x, y: 7.5, width: 17, height: 17)
            x += 21
        }
        if !currentColor.isHidden {
            currentColor.frame = CGRect(x: x, y: 7.5, width: 17, height: 17)
            x += 21
        }
        if x > 0 { x += 8 }
        sizeTitle.isHidden = stepNumber != nil || showingValue
        widthLabel.isHidden = stepNumber != nil || !showingValue
        let labelWidth = max(41, ceil(sizeTitle.intrinsicContentSize.width))
        sizeTitle.frame = CGRect(x: x, y: 7, width: labelWidth, height: 18)
        widthLabel.frame = CGRect(x: max(0, x - 4), y: 8, width: labelWidth + 14, height: 16)
        x += labelWidth + 12
        slider.frame = CGRect(x: x, y: 4, width: max(0, min(100, bounds.width - x)), height: 24)
    }

    // Host coordinates are unflipped. The 6 pt pointer is outside the capsule.
    func placeCompact(beside toolbar: CGRect, anchorX: CGFloat, in visible: CGRect, preferAbove: Bool = false) {
        precondition(compact)
        visibleArea = visible
        toolbarFrame = toolbar
        let size = bodySize
        let height = size.height + 6
        let below = toolbar.minY - 7 - height
        let above = toolbar.maxY + (mosaicMode ? 7 : 3)
        let roomAbove = above + height <= visible.maxY
        pointsDown = (preferAbove && roomAbove)
            || (below < visible.minY && (roomAbove || visible.maxY - toolbar.maxY > toolbar.minY - visible.minY))
        let x = max(visible.minX, min(anchorX - preferredTipX, visible.maxX - size.width))
        let y = max(visible.minY, min(pointsDown ? above : below, visible.maxY - height))
        tipX = min(size.width - 21, max(21, anchorX - x))
        frame = CGRect(x: x, y: y, width: size.width, height: height)
        arrangeCompact()
    }

    private func arrangeCompact() {
        dial.frame = CGRect(x: dialCenter - 18.5, y: bodyY + 6.5, width: 37, height: 33)
        currentColor.frame = CGRect(x: 149, y: bodyY + 15, width: 16, height: 16)
        for (i, swatch) in swatches.enumerated() {
            swatch.frame = CGRect(x: 64 + CGFloat(i % 4) * 21, y: bodyY + 5.5 + CGFloat(i / 4) * 19,
                                  width: 16, height: 16)
        }
        needsDisplay = true
        updateHint()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard compact, let context = NSGraphicsContext.current?.cgContext else { return }
        let body = CGRect(origin: CGPoint(x: 0, y: bodyY), size: bodySize)
        var outline = CGPath(roundedRect: body, cornerWidth: 23, cornerHeight: 23, transform: nil)
        if visibleArea != nil {
            let pointer = CGMutablePath()
            let base = pointsDown ? body.maxY - 2 : body.minY + 2
            let shoulder = pointsDown ? body.maxY : body.minY
            pointer.move(to: CGPoint(x: tipX - 6, y: base))
            pointer.addLine(to: CGPoint(x: tipX - 6, y: shoulder))
            pointer.addLine(to: CGPoint(x: tipX, y: pointsDown ? bounds.height : 0))
            pointer.addLine(to: CGPoint(x: tipX + 6, y: shoulder))
            pointer.addLine(to: CGPoint(x: tipX + 6, y: base))
            pointer.closeSubpath()
            outline = outline.union(pointer)
        }
        context.saveGState()
        context.addPath(outline)
        context.clip()
        context.setFillColor(StyleHint.surface.cgColor)
        context.fill(bounds)
        context.addPath(outline)
        context.setStrokeColor(StyleHint.edge.cgColor)
        context.setLineWidth(2)
        context.strokePath()
        if !mosaicMode {
            context.setFillColor(StyleHint.edge.cgColor)
            context.fill(CGRect(x: 55, y: bodyY + 14, width: 1, height: 18))
        }
        context.restoreGState()
        if let stepNumber {
            StepBadge.draw(stepNumber, style: style, at: CGPoint(x: dialCenter, y: bodyY + 23),
                           scale: min(1, 40 / StepBadge.width(for: stepNumber)), in: context)
        } else if dial.showFeedback {
            // In the round mosaic control, leave the lower arrow between
            // the digits and their unit. Keep long labels clear of the palette.
            let value = (mosaicMode ? "\(dial.width)  px" : dial.valueLabel) as NSString
            var attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 8, weight: .medium), .foregroundColor: StyleHint.ink
            ]
            if value.size(withAttributes: attributes).width > 31 { attributes[.kern] = -0.4 }
            let width = value.size(withAttributes: attributes).width
            let x = mosaicMode ? body.midX - width / 2 : min(35, 63 - width)
            value.draw(at: CGPoint(x: x, y: bodyY + 34), withAttributes: attributes)
        }
    }

    override var isHidden: Bool {
        didSet { if isHidden && compact { dismissFeedback() } }
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        if newSuperview == nil && compact { dismissFeedback() }
        super.viewWillMove(toSuperview: newSuperview)
    }

    private func dismissFeedback() {
        hoveredColor = nil
        dial.cancelTracking()
        hint.removeFromSuperview()
        onHintFrameChange?(nil)
    }

    private func updateHint() {
        guard !isHidden, let host = superview, let visible = visibleArea else { return }
        let previous = visibleHintFrame
        defer {
            if previous != visibleHintFrame { onHintFrameChange?(visibleHintFrame) }
        }
        if dial.showFeedback {
            hint.show(dial.help, anchor: frame.minX + dialCenter, avoiding: frame.union(toolbarFrame),
                      above: pointsDown, in: host, visible: visible)
        } else if let swatch = hoveredColor, !swatch.isHidden {
            hint.show(swatch.title, anchor: frame.minX + swatch.frame.midX, avoiding: frame.union(toolbarFrame),
                      above: pointsDown, in: host, visible: visible)
        } else {
            hint.removeFromSuperview()
        }
    }

    func update(_ style: ShapeStyle, tool: AnnotationHandoff.Tool = .rectangle, number: Int = 1) {
        let oldSize = intrinsicContentSize
        self.style = style
        stepNumber = tool == .stepNumber ? number : nil
        dial.isHidden = stepNumber != nil
        slider.isHidden = stepNumber != nil
        widthLabel.isHidden = stepNumber != nil
        textMode = tool == .text
        mosaicMode = tool == .mosaic
        highlightMode = tool == .regionHighlight
        currentColor.isHidden = mosaicMode || ShapeStyle.palette.contains(style.rgb)
        if !currentColor.isHidden { currentColor.show(style, tool: tool) }
        if oldSize != intrinsicContentSize { invalidateIntrinsicContentSize() }
        dial.textMode = textMode
        let minimum = tool == .highlighter ? FreehandGeometry.Kind.highlighter.minimumWidth : (highlightMode ? 0 : 1)
        dial.range = mosaicMode ? MosaicSource.sizes : (textMode ? 8...144 : minimum...9999)
        dial.help = textMode ? String(localized: "toolbar.fontSize.drag") : String(localized: "shape.width.drag")
        if mosaicMode { dial.help = String(localized: "mosaic.size.drag") }
        if !editorRow {
            sizeTitle.isHidden = !textMode && !mosaicMode
            sizeTitle.frame = mosaicMode ? NSRect(x: 8, y: 9, width: 90, height: 18) : NSRect(x: 185, y: 9, width: 54, height: 18)
            slider.frame = textMode ? NSRect(x: 234, y: 6, width: 55, height: 22) : NSRect(x: 244, y: 6, width: 80, height: 22)
            widthLabel.frame = textMode ? NSRect(x: 281, y: 9, width: 46, height: 18) : NSRect(x: 185, y: 9, width: 53, height: 18)
            if mosaicMode {
                slider.frame = NSRect(x: 100, y: 6, width: 103, height: 22)
                widthLabel.frame = NSRect(x: 204, y: 9, width: 46, height: 18)
            }
            if !compact && !currentColor.isHidden {
                currentColor.frame = CGRect(x: 185, y: 9, width: 16, height: 16)
                for view in [sizeTitle, widthLabel, slider] {
                    view.frame.origin.x += extraWidth
                }
            }
        }
        let title = mosaicMode ? String(localized: "mosaic.size")
            : (textMode ? String(localized: "toolbar.fontSize") : String(localized: "shape.width"))
        sizeTitle.stringValue = editorRow && !mosaicMode && !textMode ? String(localized: "editor.width") : title
        slider.setAccessibilityLabel(title)
        dial.setAccessibilityLabel(title)
        slider.tracksPixels = mosaicMode
        slider.minValue = mosaicMode || textMode ? Double(dial.range.lowerBound) : log(Double(max(1, dial.range.lowerBound)))
        slider.maxValue = mosaicMode ? 64 : (textMode ? 144 : log(highlightMode ? 10000.0 : 9999.0))
        slider.setAccessibilityIdentifier("\(tool.rawValue).width")
        dial.setAccessibilityIdentifier("\(tool.rawValue).width")
        for (i, swatch) in swatches.enumerated() {
            swatch.isHidden = mosaicMode
            swatch.setAccessibilityIdentifier("\(tool.rawValue).\(names[i])")
            swatch.chosen = swatch.tag == style.rgb
            swatch.setAccessibilityValue(swatch.chosen ? String(localized: "toolbar.selected") : nil)
        }
        dial.width = style.width
        if compact { arrangeCompact() }
        widthLabel.stringValue = "\(style.width) " + (textMode ? "pt" : "px")
        slider.doubleValue = textMode || mosaicMode ? Double(style.width) : log(Double(style.width + (highlightMode ? 1 : 0)))
        slider.setAccessibilityValueDescription(widthLabel.stringValue)
        if editorRow {
            slider.toolTip = widthLabel.stringValue
            layoutEditorRow()
        }
    }

    @objc private func choose(_ button: NSButton) {
        change(ShapeStyle(rgb: button.tag, width: style.width))
    }

    @objc private func slide(_ slider: NSSlider) {
        if textMode || mosaicMode { setWidth(Int(slider.doubleValue.rounded())) }
        else {
            let width = Int(exp(slider.doubleValue).rounded()) - (highlightMode ? 1 : 0)
            setWidth(min(9999, max(dial.range.lowerBound, width)))
        }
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

/// An exact non-preset color is a read-only indication, never a ninth action.
private final class CurrentColor: NSView {
    private var rgb = 0

    func show(_ style: ShapeStyle, tool: AnnotationHandoff.Tool) {
        rgb = style.rgb
        toolTip = style.hex
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityIdentifier("\(tool.rawValue).currentColor")
        setAccessibilityLabel(style.hex)
        setAccessibilityValue(String(localized: "toolbar.selected"))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Swatch.drawCircle(in: bounds, rgb: rgb, chosen: true)
    }
}

private final class Swatch: NSButton {
    var editorRow = false
    var onHover: ((Swatch?) -> Void)? {
        didSet {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self))
        }
    }
    override func mouseEntered(with event: NSEvent) { onHover?(self) }
    override func mouseExited(with event: NSEvent) { onHover?(nil) }
    var chosen = false { didSet { needsDisplay = true } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static func drawCircle(in bounds: CGRect, rgb: Int, chosen: Bool) {
        if chosen {
            let outline = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75))
            outline.lineWidth = 1.5
            NSColor.white.withAlphaComponent(0.9).setStroke()
            outline.stroke()
        }
        let inset: CGFloat = chosen ? 2 : 0
        let circle = bounds.insetBy(dx: inset, dy: inset)
        NSColor(cgColor: ShapeStyle(rgb: rgb).color)?.setFill()
        NSBezierPath(ovalIn: circle).fill()
        let edge = NSBezierPath(ovalIn: circle.insetBy(dx: 0.25, dy: 0.25))
        edge.lineWidth = 0.5
        NSColor.white.withAlphaComponent(0.24).setStroke()
        edge.stroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        if editorRow || onHover != nil { return Self.drawCircle(in: bounds, rgb: tag, chosen: chosen) }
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

private final class StyleHint: NSView {
    static let surface = NSColor(srgbRed: 45 / 255, green: 49 / 255, blue: 55 / 255, alpha: 1)
    static let ink = NSColor(white: 240 / 255, alpha: 1)
    static let edge = NSColor.white.withAlphaComponent(0.13)
    private let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11), .foregroundColor: StyleHint.ink
    ]
    private var lines: [NSString] = []
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        Self.surface.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        Self.edge.setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6.5, yRadius: 6.5).stroke()
        for (i, line) in lines.enumerated() {
            let size = line.size(withAttributes: attributes)
            line.draw(at: CGPoint(x: (bounds.width - size.width) / 2,
                                  y: CGFloat(5 + i * 15) + (15 - size.height) / 2), withAttributes: attributes)
        }
    }

    func show(_ value: String, anchor: CGFloat, avoiding controls: CGRect, above: Bool, in host: NSView, visible: CGRect) {
        var text = value
        if let split = text.firstIndex(where: { $0 == "," || $0 == "\u{FF0C}" }) {
            let after = text.index(after: split)
            text = String(text[...split]) + "\n" + text[after...].trimmingCharacters(in: .whitespaces)
        }
        lines = text.split(separator: "\n").map { String($0) as NSString }
        let width = lines.map { $0.size(withAttributes: attributes).width }.max() ?? 0
        let size = CGSize(width: min(visible.width, max(lines.count == 1 ? 40 : 139, ceil(width) + 18)),
                          height: CGFloat(lines.count * 15 + 10))
        let x = max(visible.minX, min(anchor - size.width / 2, visible.maxX - size.width))
        let high = controls.maxY + 5
        let low = controls.minY - size.height - 5
        let useHigh = (above && high + size.height <= visible.maxY) || low < visible.minY
        let y = max(visible.minY, min(useHigh ? high : low, visible.maxY - size.height))
        frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        needsDisplay = true
        if superview !== host { host.addSubview(self) }
    }
}

private final class WidthDial: NSView {
    var tracking: ((Bool) -> Void)?
    var feedback: (() -> Void)?
    var textMode = false
    var range = 1...9999
    var valueLabel: String { "\(width) " + (textMode ? "pt" : "px") }
    var width = 4 { didSet { needsDisplay = true; setAccessibilityValue(valueLabel) } }
    var help = "" { didSet { setAccessibilityHelp(help) } }
    var change: ((Int) -> Void)?
    private var start: (point: CGPoint, width: Int)?
    var dragging: Bool { start != nil }
    private(set) var showFeedback = false
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(String(localized: "shape.width"))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    required init?(coder: NSCoder) { nil }

    override func accessibilityPerformIncrement() -> Bool { change?(min(width + 1, range.upperBound)); return true }
    override func accessibilityPerformDecrement() -> Bool { change?(max(width - 1, range.lowerBound)); return true }

    private func updateFeedback(_ event: NSEvent?) {
        if let event {
            let p = convert(event.locationInWindow, from: nil)
            showFeedback = hypot(p.x - bounds.midX, p.y - bounds.midY) <= 12.5
        } else {
            showFeedback = false
        }
        needsDisplay = true
        feedback?()
    }

    override func mouseEntered(with event: NSEvent) { updateFeedback(event) }
    override func mouseMoved(with event: NSEvent) { updateFeedback(event) }
    override func mouseExited(with event: NSEvent) { updateFeedback(nil) }
    override func mouseDown(with event: NSEvent) {
        start = (event.locationInWindow, width)
        tracking?(true)
        updateFeedback(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let point = event.locationInWindow
        let next = ShapeStyle.draggedWidth(from: start.width, dx: point.x - start.point.x,
                                           dy: start.point.y - point.y, minimum: range.lowerBound)
        updateFeedback(event)
        let value = min(range.upperBound, max(range.lowerBound, next))
        if value != width { change?(value) }
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        start = nil
        tracking?(false)
        updateFeedback(event)
    }

    func cancelTracking() {
        let wasDragging = dragging
        start = nil
        if wasDragging { tracking?(false) }
        updateFeedback(nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // A half-pixel rim at 1x would blend into the entire saturated gap.
        let origin = context.convertToDeviceSpace(CGPoint(x: bounds.midX - 12.5, y: bounds.midY - 12.5))
        let aligned = context.convertToUserSpace(CGPoint(x: origin.x.rounded(), y: origin.y.rounded()))
        let ring = CGRect(origin: aligned, size: CGSize(width: 25, height: 25))
        let center = CGPoint(x: ring.midX, y: ring.midY)
        NSColor(white: 59 / 255, alpha: 1).setFill()
        NSBezierPath(ovalIn: ring).fill()
        StyleHint.ink.withAlphaComponent(dragging && showFeedback ? 1 : 0.68).setStroke()
        NSBezierPath(ovalIn: ring.insetBy(dx: 0.5, dy: 0.5)).stroke()
        // The design samples at 1, 4, 8, 16 and 20 map to 6, 8, 11, 16 and 18 pt.
        // Continue growing until just one device pixel separates the dot and rim.
        let scale = abs(context.ctm.a)
        let diameter = min(23 - 2 / max(1, scale), (5.5 + CGFloat(width) * 0.64).rounded())
        let inset = (25 - diameter) / 2
        StyleHint.ink.setFill()
        NSBezierPath(ovalIn: ring.insetBy(dx: inset, dy: inset)).fill()
        guard showFeedback else { return }
        let arrows = NSBezierPath()
        for direction in [CGPoint(x: 0, y: -1), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: -1, y: 0)] {
            func point(_ side: CGFloat, _ distance: CGFloat) -> CGPoint {
                CGPoint(x: center.x + direction.x * distance - direction.y * side,
                        y: center.y + direction.y * distance + direction.x * side)
            }
            arrows.move(to: point(-2, 12))
            arrows.line(to: point(0, 14))
            arrows.line(to: point(2, 12))
        }
        StyleHint.ink.setStroke()
        arrows.stroke()
    }
}
