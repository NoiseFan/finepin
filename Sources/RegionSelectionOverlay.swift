import AppKit
import CoreGraphics

@MainActor
final class SelectionOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    var blocksSelection = false
    private var overlay: SelectionOverlayView? { contentView as? SelectionOverlayView }

    override func resignKey() {
        super.resignKey()
        overlay?.scrollCapture?.lostFocus()
    }

    override func sendEvent(_ event: NSEvent) {
        if blocksSelection {
            switch event.type {
            case .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
                 .otherMouseDown, .otherMouseUp, .scrollWheel: return
            default: break
            }
        }
        if let overlay {
            if event.type == .keyDown, overlay.handleScrollKey(event) { return }
            if overlay.scrollCapture != nil {
                switch event.type {
                case .scrollWheel: overlay.scrollWheel(with: event); return
                case .rightMouseDown: overlay.rightMouseDown(with: event); return
                case .rightMouseUp, .otherMouseDown, .otherMouseUp: return
                default: break
                }
            }
        }
        super.sendEvent(event)
    }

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

    var onScroll: (() -> Void)?
    weak var scrollCapture: ScrollRegionCapture?
    private var scrollMessage: NSTextField?
    private var messageTimer: Task<Void, Never>?
    private lazy var regionToolbar = ShotToolbar(contents: .regionActions, regionScroll: onScroll != nil) { [weak self] action in
        self?.handleRegionAction(action)
    }
    private lazy var styles = ShapeStyleControls(compact: true) { [weak self] in self?.canvas?.setStyle($0) }
    private(set) var canvas: EditorCanvas?
    var initialStyles = ShapeMarkup()
    var currentStyles: ShapeMarkup { canvas?.document?.markup.stylesOnly ?? initialStyles }
    var selectedPixels: CGRect? {
        didSet {
            if selectedPixels != nil, let selection {
                sizeControl.show(selection.size, newSelection: !adjustingSelection)
                if showsRegionToolbar { updateToolbar() }
            }
        }
    }
    var pixelScale: CGFloat = 1
    lazy var board = NSPasteboard.general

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

    private var offersScroll: Bool {
        guard onScroll != nil, previewImage == nil, let selection, let selectedPixels else { return false }
        return selection != bounds && selectedPixels.size != imageSize
    }

    var canStartScroll: Bool {
        offersScroll && showsRegionToolbar && !adjustingSelection && !waitingForPin && !isSelectionSizeDisabled
            && !isEditingSelectionSize && canvas?.textInput == nil && !(window?.firstResponder is NSTextView)
            && canvas?.drawing != true && canvas?.adjustingStyle != true && window?.attachedSheet == nil
    }

    func showScrollMessage(_ message: String?) {
        messageTimer?.cancel()
        scrollMessage?.removeFromSuperview()
        scrollMessage = nil
        guard let message else { return }
        let label = NSTextField(wrappingLabelWithString: message)
        label.setAccessibilityIdentifier("scroll.failure")
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.alignment = .center
        label.textColor = .white
        label.backgroundColor = .init(white: 0.12, alpha: 0.96)
        label.drawsBackground = true
        addSubview(label)
        scrollMessage = label
        needsLayout = true
        messageTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.showScrollMessage(nil)
        }
    }

    func handleScrollKey(_ event: NSEvent) -> Bool {
        if let scrollCapture { return scrollCapture.keyDown(event) }
        guard event.keyCode == 1, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              canStartScroll else { return false }
        if !event.isARepeat { handleRegionAction(.scroll) }
        return true
    }

    private func commitSize(_ axis: SelectionSize.Axis, value: CGFloat) {
        guard selectedPixels != nil, let selection, showsRegionToolbar, !adjustingSelection, !waitingForPin,
              let next = sizeControl.state.resizing(selection, axis: axis, value: value, in: bounds),
              next != selection, SelectionSize.pixels(for: next, in: bounds, image: imageSize) != nil else { return }
        applyingSize = true
        defer { applyingSize = false }
        onAdjustSelection?(next, .committed)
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
                canvas.document?.markup = initialStyles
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
        case .scroll:
            if canStartScroll { onScroll?() }
            return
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
        regionToolbar.setRegionScrollVisible(offersScroll)
        regionToolbar.update(state: ShotToolbarState(selectedTool: canvas?.selectedTool,
                                                     canUndo: !composing && (dirty || markup?.canUndo == true),
                                                     canRedo: !composing && !dirty && markup?.canRedo == true,
                                                     canScroll: offersScroll && !waitingForPin && !composing
                                                         && canvas?.drawing != true,
                                                     canOutput: showsRegionToolbar && canvas?.drawing != true),
                             scrollToolTip: String(localized: "scroll.start", table: "ScrollCapture"))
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
            if oldValue != selection, scrollMessage != nil { showScrollMessage(nil) }
            if oldValue != selection, !adjustingSelection, let canvas {
                initialStyles = currentStyles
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
            if showsRegionToolbar { updateToolbar(); needsLayout = true }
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
        if let scrollCapture {
            scrollCapture.layout(selection: selection, visible: visibleBounds)
            sizeControl.frame = SelectionSize.frame(size: sizeControl.frame.size, beside: selection,
                                                    in: visibleBounds, avoiding: scrollCapture.preview.occupiedFrames)
            return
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
            let anchor = toolbar.minX + (regionToolbar.centerX(for: canvas.selectedTool ?? .rectangle) ?? 0)
            let dialCenterX: CGFloat = 30 // Center of the compact WidthDial ring.
            let x = max(visibleBounds.minX, min(anchor - dialCenterX, visibleBounds.maxX - size.width))
            let y = max(visibleBounds.minY, min(useAbove ? above : below, visibleBounds.maxY - size.height))
            styles.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
        var obstacles = [regionToolbar, pinButton, styles].filter { $0.superview != nil && !$0.isHidden }.map(\.frame)
        if pinMode == .live, !pinNotice.isHidden { obstacles.append(pinNotice.frame) }
        sizeControl.frame = SelectionSize.frame(size: sizeControl.frame.size, beside: selection,
                                                in: visibleBounds, avoiding: obstacles)
        if let label = scrollMessage {
            label.preferredMaxLayoutWidth = min(visibleBounds.width, ceil(label.attributedStringValue.size().width) + 16)
            let size = CGSize(width: label.preferredMaxLayoutWidth, height: ceil(label.intrinsicContentSize.height) + 8)
            let anchor = CGRect(x: visibleBounds.midX - size.width / 2, y: visibleBounds.maxY - 20, width: 0, height: 0)
            label.frame = SelectionSize.frame(size: size, beside: anchor, in: visibleBounds,
                                              avoiding: obstacles + [sizeControl.frame])
        }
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
        if isSelectionSizeDisabled, let selection, scrollCapture != nil {
            // A fully transparent hole in a nonopaque panel lets pointer
            // events through to the application underneath.
            NSColor.black.withAlphaComponent(0.18).setFill()
            dirtyRect.fill(using: .copy)
            NSColor.black.withAlphaComponent(0.01).setFill()
            selection.fill(using: .copy)
            drawSelectionBorder(in: selection)
            return
        }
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
        drawSelectionBorder(in: selection)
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
    // Adjustments keep the toolbar and live crop visible before mouse-up.
    enum SelectionUpdate { case dragPreview, adjustmentPreview, committed }

    var onAdjustSelection: ((CGRect, SelectionUpdate) -> Void)?
    private var applyingSize = false
    private var adjustment: SelectionSize.Adjustment?
    var adjustingSelection: Bool { applyingSize || adjustment != nil }

    private func drawSelectionBorder(in rect: CGRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        sizeControl.drawOutline(in: rect, context: context)
        guard showsRegionToolbar, selectedPixels != nil else { return }
        sizeControl.drawHandles(in: rect, context: context)
    }

    // The overlay already painted the corners below the canvas. Repaint
    // over committed marks, never over a moving preview or a control ring.
    func drawSelectionHandles(in rect: CGRect) {
        guard showsRegionToolbar, selectedPixels != nil, let canvas, !canvas.drawing,
              let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        if let document = canvas.document, let selected = document.markup.selected,
           !document.markup.marks[selected].hiddenByCrop(document.size), let viewport = canvas.viewport {
            // Protect the full six-point hit area plus the fringe of an
            // antialiased device pixel, independent of the annotation style.
            let hitRadius: CGFloat = 6
            let pixel = context.convertToUserSpace(CGSize(width: 1, height: 1))
            let radius = hitRadius + hypot(pixel.width, pixel.height)
            let visible = rect.intersection(viewport.frame)
            context.clip(to: rect)
            for (point, _) in document.markup.marks[selected].handles {
                let center = CGPoint(x: viewport.frame.minX + point.x * viewport.scale,
                                     y: viewport.frame.maxY - point.y * viewport.scale)
                let dx = max(0, visible.minX - center.x, center.x - visible.maxX)
                let dy = max(0, visible.minY - center.y, center.y - visible.maxY)
                guard hypot(dx, dy) < hitRadius else { continue }
                let disk = CGRect(origin: center, size: .zero).insetBy(dx: -radius, dy: -radius)
                guard disk.intersects(rect), !rect.insetBy(dx: 2, dy: 2).contains(disk) else { continue }
                // Intersect holes one at a time so overlapping circles stay excluded.
                context.addRect(rect)
                context.addEllipse(in: disk)
                context.clip(using: .evenOdd)
            }
        }
        sizeControl.drawHandles(in: rect, context: context)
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
        guard let canvas, hit === canvas, let selection, showsRegionToolbar,
              sizeControl.state.handle(at: local, in: selection) != nil else { return hit }
        return annotationHandle(at: local, in: selection) ? canvas : self
    }

    private func adjust(to point: CGPoint, update: SelectionUpdate) {
        guard let adjustment,
              let next = sizeControl.state.adjusted(adjustment, to: point, in: bounds, image: imageSize) else { return }
        onAdjustSelection?(next, update)
    }

    override func mouseDown(with event: NSEvent) {
        guard !waitingForPin, !isSelectionSizeDisabled else { return }
        if canvas?.textInput != nil {
            _ = canvas?.finishText()
            return
        }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if showsRegionToolbar, let selection,
           let drag = sizeControl.state.adjustment(at: point, selection: selection, pixels: selectedPixels,
                                                   toolActive: canvas?.toolActive == true) {
            adjustment = drag
            return
        }
        onPointerDown(point, event.modifierFlags.contains(.shift))
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isSelectionSizeDisabled else { return }
        if adjustingSelection {
            adjust(to: convert(event.locationInWindow, from: nil), update: .adjustmentPreview)
            return
        }
        onPointerMove(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard !isSelectionSizeDisabled else { return }
        if adjustingSelection {
            adjust(to: convert(event.locationInWindow, from: nil), update: .committed)
            adjustment = nil
            updateToolbar()
            window?.makeFirstResponder(canvas ?? self)
            return
        }
        onPointerUp(convert(event.locationInWindow, from: nil), event.modifierFlags.contains(.shift))
    }

    override func scrollWheel(with event: NSEvent) {
        guard let scrollCapture else { super.scrollWheel(with: event); return }
        scrollCapture.wheel(event)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let scrollCapture else { super.rightMouseDown(with: event); return }
        scrollCapture.showMenu(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        guard scrollCapture == nil else { return }
        onPointerMove(convert(event.locationInWindow, from: nil))
    }

    override func flagsChanged(with event: NSEvent) {
        guard scrollCapture == nil else { return }
        onShiftChanged(event.modifierFlags.contains(.shift))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let scrollCapture, event.type == .keyDown, event.modifierFlags.contains(.command) {
            return scrollCapture.keyDown(event)
        }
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
        if handleScrollKey(event) { return }
        if scrollCapture != nil || (event.keyCode == 1 && !event.modifierFlags.contains(.command)) {
            super.keyDown(with: event)
            return
        }
        guard !isEditingSelectionSize else { return }
        if waitingForPin || isSelectionSizeDisabled {
            if event.keyCode == 53 { onCancel() }
            return
        }
        if let adjustment {
            if event.keyCode == 53 {
                onAdjustSelection?(adjustment.selection, .adjustmentPreview)
                self.adjustment = nil
                updateToolbar()
                window?.makeFirstResponder(canvas ?? self)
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
