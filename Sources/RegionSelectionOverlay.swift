import AppKit
import CoreGraphics

@MainActor
final class SelectionOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(frame: NSRect) {
        super.init(contentRect: frame,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
    }
}

@MainActor
final class SelectionOverlayView: NSView {
    struct ShortcutHintLayout {
        let textRect: CGRect
        let backgroundRect: CGRect
    }

    let image: CGImage
    let displayID: CGDirectDisplayID
    private let onPointerDown: (CGPoint, Bool) -> Void
    private let onPointerMove: (CGPoint) -> Void
    private let onPointerUp: (CGPoint, Bool) -> Void
    private let onShiftChanged: (Bool) -> Void
    private let onZoomIn: () -> Void
    private let onZoomOut: () -> Void
    private let onCopyColor: () -> Void
    private let onOutput: (ShotToolbarOutput) -> Void
    private let onFullScreen: (NSEvent) -> Void
    private let onRestore: (NSEvent) -> Void
    private let onCancel: () -> Void
    private var trackingArea: NSTrackingArea?
    var showsWaitingHint = true { didSet { needsDisplay = true } }
    var windowSelectionMode = false { didSet { needsDisplay = true } }
    var selectedWindowRects: [CGRect] = [] { didSet { needsDisplay = true } }
    var hoveredWindowRect: CGRect? { didSet { needsDisplay = true } }
    var windowSelectionMessage: String? { didSet { needsDisplay = true } }
    private var magnifierSampler: MagnifierSampler?
    private var magnifierZoom = MagnifierZoom()
    private var magnifierSample: MagnifierSampler.Sample?
    private var magnifierPlacement: MagnifierPlacement?
    var onPin: (() -> Void)?
    var pinMode: PinMode = .still {
        didSet {
            if pinMode == .live {
                pinButton.toolTip = String(localized: "pin.live.create")
                pinButton.setAccessibilityLabel(pinButton.toolTip)
                pinButton.setAccessibilityHelp(String(localized: "pin.live.help"))
            }
        }
    }
    private lazy var pinNotice = PinButton.liveNotice()
    var waitingForPin = false {
        didSet {
            pinNotice.stringValue = waitingForPin ? String(localized: "pin.live.waiting") : String(localized: "pin.live.help")
            if waitingForPin { window?.makeFirstResponder(self) }
            updateToolbar()
            needsLayout = true
        }
    }
    private lazy var pinButton = PinButton(.create, target: self, action: #selector(pinSelection))
    @objc private func pinSelection() { handleRegionAction(.pin) }

    private lazy var regionToolbar = ShotToolbar(contents: .regionActions) { [weak self] action in
        self?.handleRegionAction(action)
    }
    private lazy var styles = ShapeStyleControls(compact: true) { [weak self] in self?.canvas?.setStyle($0) }
    private(set) var canvas: EditorCanvas?
    var selectedPixels: CGRect? {
        didSet {
            if let selectedPixels {
                sizeControl.show(selectedPixels.size, newSelection: !adjustingSelection)
            }
        }
    }
    var pixelScale: CGFloat = 1
    var board = NSPasteboard.general

    private var imageSize: CGSize { CGSize(width: image.width, height: image.height) }
    private lazy var sizeControl: SelectionSizeControl = {
        let control = SelectionSizeControl()
        control.canEdit = { [weak self] in
            guard let self, self.showsRegionToolbar, !self.waitingForPin, !self.adjustingSelection,
                  !self.isSelectionSizeDisabled, self.window?.attachedSheet == nil,
                  self.canvas?.drawing != true, self.canvas?.adjustingStyle != true else { return false }
            return self.canvas?.finishText() != false
        }
        control.onCommit = { [weak self] axis, value in self?.commitSize(axis, value: value) }
        control.onFinish = { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.canvas ?? self)
        }
        return control
    }()
    var isEditingSelectionSize: Bool { sizeControl.isEditing }
    var isSelectionSizeDisabled: Bool { sizeControl.isDisabled }

    private func commitSize(_ axis: SelectionSize.Axis, value: Int) {
        guard let pixels = selectedPixels, showsRegionToolbar, !adjustingSelection, !waitingForPin,
              let next = sizeControl.state.resizing(pixels, axis: axis, value: value, image: imageSize),
              next != pixels else { return }
        applyingSize = true
        defer { applyingSize = false }
        onAdjustSelection?(SelectionSize.points(for: next, in: bounds, image: imageSize))
    }

    /// Freeze after startup checks. Keep the primary controls and the original
    /// canvas alive but hidden until the first frame succeeds or startup fails.
    @discardableResult
    func setSelectionSizeDisabled(_ disabled: Bool) -> Bool {
        guard disabled != isSelectionSizeDisabled else { return true }
        guard let selection, selectedPixels != nil, !adjustingSelection, !waitingForPin else { return false }
        if disabled {
            guard showsRegionToolbar, window?.attachedSheet == nil,
                  canvas?.drawing != true, canvas?.adjustingStyle != true,
                  canvas?.textInput == nil, !isEditingSelectionSize else { return false }
        }
        sizeControl.setFrozenPoints(disabled ? selection.size : nil)
        canvas?.isHidden = disabled
        showsRegionToolbar = !disabled
        window?.makeFirstResponder(disabled ? self : (canvas ?? self))
        needsDisplay = true
        needsLayout = true
        return true
    }

    private func handleRegionAction(_ action: ShotToolbarAction) {
        guard showsRegionToolbar, !adjustingSelection, !waitingForPin, !isSelectionSizeDisabled,
              window?.attachedSheet == nil else { return }
        if isEditingSelectionSize {
            if action == .cancel { sizeControl.discardEditing() }
            guard window?.makeFirstResponder(canvas ?? self) == true else { return }
        }
        if action != .output(.editor), action != .cancel {
            guard !(action == .redo && canvas?.dirtyText == true), canvas?.finishText() != false else { return }
        }
        switch action {
        case .tool(let tool):
            if let canvas {
                canvas.select(tool)
            } else {
                guard let selectedPixels, let crop = image.cropping(to: selectedPixels) else { return }
                let canvas = EditorCanvas()
                canvas.embedded = true
                canvas.document = EditorDocument(crop: crop, scale: pixelScale,
                                                 mosaic: MosaicSource(image: image), offset: selectedPixels.origin)
                canvas.textBoard = board
                if tool != .rectangle { canvas.select(tool) }
                styles.tracking = { [weak canvas] in canvas?.styleTracking($0) }
                canvas.onAction = { [weak self] in self?.handleRegionAction($0) }
                canvas.onChange = { [weak self] in self?.updateToolbar() }
                self.canvas = canvas
                addSubview(canvas, positioned: .below, relativeTo: regionToolbar)
                addSubview(styles)
                needsLayout = true
            }
        case .pin:
            guard canvas?.drawing != true, canvas?.adjustingStyle != true else { return }
            onPin?()
            return
        case .undo:
            canvas?.cancelStroke()
            canvas?.document?.undo()
        case .redo:
            canvas?.cancelStroke()
            canvas?.document?.redo()
        case .cancel:
            onCancel()
            return
        case .output(let output):
            if canvas?.drawing != true { onOutput(output) }
            return
        default: return
        }
        window?.makeFirstResponder(canvas ?? self)
        updateToolbar()
    }

    private func updateToolbar() {
        let active = canvas?.toolActive == true
        let markup = canvas?.document?.markup
        if let markup, let canvas { styles.update(canvas.currentStyle, tool: markup.tool) }
        if styles.superview != nil {
            styles.isHidden = !active || !showsRegionToolbar || isSelectionSizeDisabled
            needsLayout = true
        }
        sizeControl.isHidden = waitingForPin || (!showsRegionToolbar && !isSelectionSizeDisabled)
        let dirty = canvas?.dirtyText == true
        let composing = canvas?.textInput?.hasMarkedText() == true
        pinButton.isEnabled = showsRegionToolbar && !waitingForPin && canvas?.drawing != true && !composing
        regionToolbar.update(state: ShotToolbarState(selectedTool: canvas?.selectedTool,
                                                     canUndo: !composing && (dirty || markup?.canUndo == true),
                                                     canRedo: !composing && !dirty && markup?.canRedo == true,
                                                     canOutput: showsRegionToolbar && canvas?.drawing != true))
    }

    var showsRegionToolbar = false {
        didSet {
            guard showsRegionToolbar != oldValue else { return }
            if showsRegionToolbar, regionToolbar.superview == nil {
                addSubview(regionToolbar)
                addSubview(pinButton)
                addSubview(sizeControl)
                if pinMode == .live { addSubview(pinNotice) }
            }
            regionToolbar.isHidden = !showsRegionToolbar
            pinButton.isHidden = !showsRegionToolbar
            if pinMode == .live { pinNotice.isHidden = !showsRegionToolbar }
            updateToolbar()
            needsLayout = true
        }
    }
    var magnifierVisible = true { didSet { needsDisplay = true } }
    var selection: CGRect? {
        didSet {
            needsDisplay = true
            if oldValue != selection, !adjustingSelection, let canvas {
                canvas.removeFromSuperview()
                styles.removeFromSuperview()
                self.canvas = nil
                updateToolbar()
            }
            if selection == nil {
                sizeControl.discardEditing()
                selectedPixels = nil
                if showsRegionToolbar { showsRegionToolbar = false }
            }
            if showsRegionToolbar { needsLayout = true }
        }
    }
    var previewImage: CGImage? {
        didSet {
            needsDisplay = true
        }
    }

    init(image: CGImage,
         displayID: CGDirectDisplayID,
         onPointerDown: @escaping (CGPoint, Bool) -> Void,
         onPointerMove: @escaping (CGPoint) -> Void,
         onPointerUp: @escaping (CGPoint, Bool) -> Void,
         onShiftChanged: @escaping (Bool) -> Void,
         onZoomIn: @escaping () -> Void,
         onZoomOut: @escaping () -> Void,
         onCopyColor: @escaping () -> Void,
         onOutput: @escaping (ShotToolbarOutput) -> Void,
         onFullScreen: @escaping (NSEvent) -> Void,
         onRestore: @escaping (NSEvent) -> Void,
         onCancel: @escaping () -> Void) {
        self.image = image
        self.displayID = displayID
        self.onPointerDown = onPointerDown
        self.onPointerMove = onPointerMove
        self.onPointerUp = onPointerUp
        self.onShiftChanged = onShiftChanged
        self.onZoomIn = onZoomIn
        self.onZoomOut = onZoomOut
        self.onCopyColor = onCopyColor
        self.onOutput = onOutput
        self.onFullScreen = onFullScreen
        self.onRestore = onRestore
        self.onCancel = onCancel
        super.init(frame: .zero)
        wantsLayer = true
        magnifierSampler = MagnifierSampler(image: image)
#if DEBUG
        Self.validateMagnifierZoomKeyMapping()
#endif
#if DEBUG
        Self.validateShortcutHintLayout()
#endif
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        guard showsRegionToolbar || isSelectionSizeDisabled, let selection else { return }
        let visibleBounds: CGRect
        if let window, let screen = window.screen {
            visibleBounds = convert(window.convertFromScreen(screen.visibleFrame), from: nil).intersection(bounds)
        } else {
            visibleBounds = bounds
        }
        regionToolbar.frame = ShotToolbarLayout.frame(size: regionToolbar.preferredSize,
                                                       beside: selection, in: visibleBounds)
        pinButton.frame = PinPlacement.buttonFrame(for: selection, avoiding: regionToolbar.frame, in: visibleBounds)
        if pinMode == .live {
            let width = min(visibleBounds.width - 20, pinNotice.intrinsicContentSize.width + 18)
            let x = visibleBounds.midX - width / 2
            var frame = CGRect(x: x, y: visibleBounds.maxY - 36, width: width, height: 24)
            if frame.intersects(pinButton.frame) || frame.intersects(regionToolbar.frame) {
                frame.origin.y = visibleBounds.minY + 12
            }
            pinNotice.frame = frame
        }
        if let canvas {
            canvas.frame = selection
            let size = styles.intrinsicContentSize
            let toolbar = regionToolbar.frame
            let below = toolbar.minY - size.height - 6
            let above = toolbar.maxY + 6
            let preferAbove = toolbar.minY >= selection.maxY
            let useAbove = below < visibleBounds.minY || (preferAbove && above + size.height <= visibleBounds.maxY)
            let buttonStep = ShotToolbarLayout.buttonSide + ShotToolbarLayout.interButtonSpacing
            let offset: CGFloat = switch canvas.selectedTool {
            case .mosaic: 3
            case .text: 2
            case .arrow: 1
            default: 0
            }
            let anchor = toolbar.minX + offset * buttonStep
            let x = max(visibleBounds.minX, min(anchor - 2, visibleBounds.maxX - size.width))
            let y = max(visibleBounds.minY, min(useAbove ? above : below, visibleBounds.maxY - size.height))
            styles.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
        var obstacles = [regionToolbar, pinButton, styles].filter { $0.superview != nil && !$0.isHidden }.map(\.frame)
        if pinMode == .live, !pinNotice.isHidden { obstacles.append(pinNotice.frame) }
        sizeControl.frame = SelectionSize.frame(size: sizeControl.frame.size, beside: selection,
                                                in: visibleBounds, avoiding: obstacles)
    }

    override func updateTrackingAreas() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.activeAlways, .mouseMoved, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let previewImage {
            NSColor.black.withAlphaComponent(0.78).setFill()
            bounds.fill(using: .sourceOver)
            let available = bounds.insetBy(dx: min(80, bounds.width * 0.08),
                                           dy: min(80, bounds.height * 0.08))
            let imageSize = CGSize(width: previewImage.width, height: previewImage.height)
            let scale = min(available.width / max(imageSize.width, 1),
                            available.height / max(imageSize.height, 1))
            let previewSize = CGSize(width: imageSize.width * scale,
                                     height: imageSize.height * scale)
            let previewRect = CGRect(x: available.midX - previewSize.width / 2,
                                     y: available.midY - previewSize.height / 2,
                                     width: previewSize.width,
                                     height: previewSize.height)
            NSColor.white.setFill()
            previewRect.fill(using: .sourceOver)
            NSImage(cgImage: previewImage, size: previewSize).draw(in: previewRect)
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: previewRect)
            border.lineWidth = 2
            border.stroke()
        } else {
            NSImage(cgImage: image, size: bounds.size).draw(in: bounds)
            NSColor.black.withAlphaComponent(0.18).setFill()
            dirtyRect.fill(using: .sourceOver)
        }

        if showsWaitingHint {
            let hint = String(localized: "capture.shortcut.hint")
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor.white
            ]
            if let layout = Self.shortcutHintLayout(text: hint, bounds: bounds, attributes: attributes) {
                NSColor.black.withAlphaComponent(0.72).setFill()
                layout.backgroundRect.fill(using: .sourceOver)
                (hint as NSString).draw(with: layout.textRect,
                                        options: [.usesLineFragmentOrigin, .usesFontLeading],
                                        attributes: attributes)
            }
        }

        if (windowSelectionMode && selection == nil) || previewImage != nil {
            for rect in selectedWindowRects {
                NSColor.systemGreen.setStroke()
                let path = NSBezierPath(rect: rect)
                path.lineWidth = 3
                path.stroke()
            }
            if let hoveredWindowRect {
                NSColor.systemYellow.setStroke()
                let path = NSBezierPath(rect: hoveredWindowRect)
                path.lineWidth = 2
                path.setLineDash([6, 4], count: 2, phase: 0)
                path.stroke()
            }
            if let windowSelectionMessage {
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                    .foregroundColor: NSColor.white
                ]
                let rect = CGRect(x: 24, y: 24, width: bounds.width - 48, height: 22)
                NSColor.black.withAlphaComponent(0.72).setFill()
                rect.insetBy(dx: -10, dy: -5).fill(using: .sourceOver)
                (windowSelectionMessage as NSString).draw(in: rect, withAttributes: attributes)
            }
        }

        if magnifierVisible, let sample = magnifierSample, let placement = magnifierPlacement {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: placement.frame).addClip()
            let image = NSImage(cgImage: sample.patch,
                                size: CGSize(width: 120, height: 120))
            image.draw(in: placement.frame.offsetBy(dx: -placement.drawingOrigin.x,
                                                     dy: -placement.drawingOrigin.y),
                       from: .zero, operation: .copy, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            NSColor.systemBlue.setStroke()
            let border = NSBezierPath(rect: placement.frame)
            border.lineWidth = 2
            border.stroke()
            let cell = CGFloat(120 / max(sample.patch.width, 1))
            let crosshair = CGPoint(x: placement.frame.minX + placement.drawingOrigin.x
                                      + sample.centerCell.x * cell + cell / 2,
                                    y: placement.frame.minY + placement.drawingOrigin.y
                                      + sample.centerCell.y * cell + cell / 2)
            NSColor.systemBlue.setStroke()
            let cross = NSBezierPath()
            cross.move(to: CGPoint(x: crosshair.x - 8, y: crosshair.y))
            cross.line(to: CGPoint(x: crosshair.x + 8, y: crosshair.y))
            cross.move(to: CGPoint(x: crosshair.x, y: crosshair.y - 8))
            cross.line(to: CGPoint(x: crosshair.x, y: crosshair.y + 8))
            cross.lineWidth = 2
            cross.stroke()
            if let color = sample.colorHex {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: NSColor.white
                ]
                let badge = CGRect(x: placement.frame.minX + 6,
                                   y: placement.frame.minY + 6,
                                   width: 76, height: 18)
                NSColor.black.withAlphaComponent(0.75).setFill()
                badge.fill(using: .sourceOver)
                (color as NSString).draw(in: badge, withAttributes: attrs)
            }
        }

        guard let selection else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: selection).addClip()
        NSImage(cgImage: image, size: bounds.size).draw(in: bounds)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.setStroke()
        let path = NSBezierPath(rect: selection)
        path.lineWidth = 2
        path.stroke()
        if canvas != nil {
            drawSelectionHandles(in: selection)
        }
    }

    static func shortcutHintLayout(text: String,
                                   bounds: CGRect,
                                   attributes: [NSAttributedString.Key: Any]) -> ShortcutHintLayout? {
        let horizontalInset: CGFloat = 24
        let verticalInset: CGFloat = 24
        let textPadding: CGFloat = 20
        let maximumTextWidth = bounds.width - horizontalInset * 2 - textPadding
        let maximumTextHeight = bounds.height - verticalInset * 2 - 10
        guard maximumTextWidth > 0, maximumTextHeight > 0 else { return nil }
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: maximumTextWidth, height: maximumTextHeight),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes
        ).integral
        guard measured.width > 0, measured.height > 0, measured.height <= maximumTextHeight else { return nil }
        let textRect = CGRect(x: horizontalInset,
                              y: horizontalInset,
                              width: min(maximumTextWidth, measured.width),
                              height: measured.height)
        let backgroundRect = textRect.insetBy(dx: -10, dy: -5)
        guard bounds.contains(backgroundRect) else { return nil }
        return ShortcutHintLayout(textRect: textRect, backgroundRect: backgroundRect)
    }

#if DEBUG
    static func validateShortcutHintLayout() {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        assert(shortcutHintLayout(text: "Press F for full screen · R to restore last region",
                                  bounds: CGRect(x: 0, y: 0, width: 25, height: 29),
                                  attributes: attributes) == nil)
        assert(shortcutHintLayout(text: String(localized: "capture.shortcut.hint"),
                                  bounds: CGRect(x: 0, y: 0, width: 240, height: 180),
                                  attributes: attributes) != nil)
    }
#endif

    // Both field edits and handle drags preserve an existing annotation canvas.
    var onAdjustSelection: ((CGRect) -> Void)?
    private var applyingSize = false
    private var adjustment: (selection: CGRect, pixels: CGRect, start: CGPoint, handle: RectangleHandle?)?
    var adjustingSelection: Bool { applyingSize || adjustment != nil }

    private func selectionHandle(at point: CGPoint) -> RectangleHandle? {
        guard let selection, canvas != nil, !isSelectionSizeDisabled else { return nil }
        func distance(_ handle: RectangleHandle) -> CGFloat {
            let center = handle.point(in: selection)
            return hypot(center.x - point.x, center.y - point.y)
        }
        return RectangleHandle.allCases.filter { distance($0) <= 6 }.min { distance($0) < distance($1) }
    }

    func drawSelectionHandles(in rect: CGRect) {
        guard !isSelectionSizeDisabled else { return }
        NSColor.white.setFill()
        NSColor.black.withAlphaComponent(0.6).setStroke()
        for handle in RectangleHandle.allCases {
            let center = handle.point(in: rect)
            if annotationHandle(at: center, in: rect) { continue }
            let circle = NSBezierPath(ovalIn: CGRect(origin: center, size: .zero).insetBy(dx: -4, dy: -4))
            circle.fill()
            circle.stroke()
        }
    }

    private func annotationHandle(at point: CGPoint, in rect: CGRect) -> Bool {
        guard let canvas, let viewport = canvas.viewport, let document = canvas.document,
              document.markup.selected != nil else { return false }
        let local = CGPoint(x: point.x - rect.minX, y: point.y - rect.minY)
        return document.markup.handle(at: viewport.pixel(at: local), scale: viewport.scale,
                                      imageSize: document.size) != nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if waitingForPin { return hit == nil ? nil : self }
        let local = convert(point, from: superview)
        guard let canvas, hit === canvas, let selection, selectionHandle(at: local) != nil else { return hit }
        return annotationHandle(at: local, in: selection) ? canvas : self
    }

    private func adjust(to point: CGPoint) {
        guard let adjustment else { return }
        let rect = adjustment.selection
        let dx = point.x - adjustment.start.x
        let dy = point.y - adjustment.start.y
        if let handle = adjustment.handle {
            let unit = handle.point(in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let delta = CGSize(width: dx * imageSize.width / bounds.width, height: dy * imageSize.height / bounds.height)
            if let pixels = sizeControl.state.dragging(adjustment.pixels, handle: unit, delta: delta, image: imageSize) {
                onAdjustSelection?(SelectionSize.points(for: pixels, in: bounds, image: imageSize))
                return
            }
            let next = handle.resized(rect, delta: CGSize(width: dx, height: dy), constrained: false, allowFlip: false)
            onAdjustSelection?(next.intersection(bounds))
        } else {
            let x = min(bounds.maxX - rect.maxX, max(bounds.minX - rect.minX, dx))
            let y = min(bounds.maxY - rect.maxY, max(bounds.minY - rect.minY, dy))
            onAdjustSelection?(rect.offsetBy(dx: x, dy: y))
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard !waitingForPin, !isSelectionSizeDisabled else { return }
        if canvas?.textInput != nil {
            _ = canvas?.finishText()
            return
        }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if let canvas, let selection, let selectedPixels, showsRegionToolbar {
            let handle = selectionHandle(at: point)
            if handle != nil || (!canvas.toolActive && selection.contains(point)) {
                adjustment = (selection, selectedPixels, point, handle)
                return
            }
        }
        onPointerDown(point, event.modifierFlags.contains(.shift))
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isSelectionSizeDisabled else { return }
        if adjustingSelection { adjust(to: convert(event.locationInWindow, from: nil)); return }
        onPointerMove(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard !isSelectionSizeDisabled else { return }
        if adjustingSelection {
            adjust(to: convert(event.locationInWindow, from: nil))
            adjustment = nil
            window?.makeFirstResponder(canvas)
            return
        }
        onPointerUp(convert(event.locationInWindow, from: nil), event.modifierFlags.contains(.shift))
    }

    override func mouseMoved(with event: NSEvent) {
        onPointerMove(convert(event.locationInWindow, from: nil))
    }

    override func flagsChanged(with event: NSEvent) {
        onShiftChanged(event.modifierFlags.contains(.shift))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isEditingSelectionSize, let editor = window?.firstResponder as? NSTextView,
              event.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: event) }
        switch event.keyCode {
        case 0: editor.selectAll(nil)
        case 7: editor.cut(nil)
        case 8: editor.copy(nil)
        case 9: editor.pasteAsPlainText(nil)
        case 1, 31: break // Save and Open Editor belong to the canvas.
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard !isEditingSelectionSize else { return }
        if waitingForPin || isSelectionSizeDisabled {
            if event.keyCode == 53 { onCancel() }
            return
        }
        if let adjustment {
            if event.keyCode == 53 {
                onAdjustSelection?(adjustment.selection)
                self.adjustment = nil
                window?.makeFirstResponder(canvas)
            }
            return
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 53:
            if canvas?.drawing == true { canvas?.cancelStroke() } else { onCancel() }
        case 51, 117:
            canvas?.deleteSelection()
        case 6 where modifiers == .command:
            handleRegionAction(.undo)
        case 6 where modifiers == [.command, .shift]:
            handleRegionAction(.redo)
        case 17 where modifiers.subtracting(.capsLock).isEmpty && !event.isARepeat && canvas?.textInput == nil:
            pinSelection()
        case 3 where modifiers.isEmpty:
            onFullScreen(event)
        case 15 where modifiers.isEmpty:
            onRestore(event)
        case 24 where modifiers.isEmpty || modifiers == .shift:
            onZoomIn()
        case 27 where modifiers.isEmpty:
            onZoomOut()
        case 8 where modifiers.isEmpty:
            onCopyColor()
        case 36, 76:
            onOutput(.copy)
        case 8 where modifiers == .command:
            onOutput(.copy)
        case 1 where modifiers == .command:
            onOutput(.saveAs)
        case 31 where modifiers == .command:
            onOutput(.editor)
        default:
            super.keyDown(with: event)
        }
    }

    func updateMagnifier(at point: CGPoint) {
        guard magnifierVisible, let magnifierSampler else { return }
        magnifierSample = magnifierSampler.sample(at: point, in: bounds, zoom: magnifierZoom)
        magnifierPlacement = magnifierSample.flatMap { _ in
            MagnifierPlacement(pointer: point, canvas: bounds, selection: selection)
        }
        needsDisplay = true
    }

#if DEBUG
    static func magnifierZoomDirection(keyCode: UInt16,
                                       modifiers: NSEvent.ModifierFlags) -> Bool? {
        let allowed = modifiers.intersection(.deviceIndependentFlagsMask)
        switch keyCode {
        case 24 where allowed.isEmpty || allowed == .shift: return true
        case 27 where allowed.isEmpty: return false
        default: return nil
        }
    }

    static func validateMagnifierZoomKeyMapping() {
        assert(magnifierZoomDirection(keyCode: 24, modifiers: []) == true)
        assert(magnifierZoomDirection(keyCode: 24, modifiers: .shift) == true)
        assert(magnifierZoomDirection(keyCode: 27, modifiers: []) == false)
        assert(magnifierZoomDirection(keyCode: 20, modifiers: []) == nil)
        assert(magnifierZoomDirection(keyCode: 24, modifiers: .command) == nil)
        assert(magnifierZoomDirection(keyCode: 27, modifiers: .option) == nil)
    }
#endif

    func changeMagnifierZoom(increasing: Bool) {
        magnifierZoom = increasing ? magnifierZoom.zoomIn() : magnifierZoom.zoomOut()
        if let eventPoint = window?.mouseLocationOutsideOfEventStream {
            updateMagnifier(at: convert(eventPoint, from: nil))
        }
    }

    func setMagnifierVisible(_ visible: Bool) {
        magnifierVisible = visible
        if !visible {
            magnifierSample = nil
            magnifierPlacement = nil
        }
    }

    @MainActor
    func copyMagnifierColor(to pasteboard: NSPasteboard) -> Bool {
        MagnifierSampler.copyColor(magnifierSample?.colorHex, to: pasteboard)
    }
}
