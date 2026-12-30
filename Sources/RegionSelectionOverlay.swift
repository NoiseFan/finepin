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
    private var magnifierPointer: CGPoint?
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
    private enum MagnifierMode { case visible, emptyShift, hidden }
    private var magnifierMode = MagnifierMode.visible {
        didSet {
            if !magnifierVisible {
                magnifierSample = nil
                magnifierPlacement = nil
                magnifierPointer = nil
            }
            needsDisplay = true
        }
    }
    var magnifierVisible: Bool { magnifierMode == .visible }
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
        let preferred = ShotToolbarLayout.frame(size: regionToolbar.preferredSize, beside: selection, in: visibleBounds)
        let actions = PinPlacement.actionFrames(for: selection, toolbar: preferred, in: visibleBounds)
        regionToolbar.frame = actions.toolbar
        pinButton.frame = actions.pin
        if let canvas {
            canvas.frame = selection
            let toolbar = regionToolbar.frame
            let anchor = toolbar.minX + (regionToolbar.centerX(for: canvas.selectedTool ?? .rectangle) ?? 0)
            styles.placeCompact(beside: toolbar, anchorX: anchor, in: visibleBounds,
                                preferAbove: toolbar.minY >= selection.maxY)
        }
        // Move the style panel and toolbar together so the pointer stays on the active tool.
        if styles.superview != nil, !styles.isHidden, styles.frame.intersects(actions.pin) {
            let group = actions.toolbar.union(styles.frame)
            if let moved = PinPlacement.clearing(actions.pin, moving: group, in: visibleBounds) {
                let dx = moved.minX - group.minX
                let dy = moved.minY - group.minY
                regionToolbar.frame = actions.toolbar.offsetBy(dx: dx, dy: dy)
                styles.frame = styles.frame.offsetBy(dx: dx, dy: dy)
            }
        }
        var obstacles = [regionToolbar, pinButton, styles].filter { $0.superview != nil && !$0.isHidden }.map(\.frame)
        sizeControl.frame = SelectionSize.frame(size: sizeControl.frame.size, beside: selection,
                                                in: visibleBounds, avoiding: obstacles)
        if pinMode == .live, !pinNotice.isHidden {
            if !sizeControl.isHidden { obstacles.append(sizeControl.frame) }
            let width = min(visibleBounds.width - 20, pinNotice.intrinsicContentSize.width + 18)
            // The shared style hint is a sibling and can appear between layout passes.
            let placeNotice: (CGRect?) -> Void = { [weak pinNotice, obstacles] hint in
                let blocked = hint.map { obstacles + [$0] } ?? obstacles
                pinNotice?.frame = PinPlacement.noticeFrame(width: width, in: visibleBounds, avoiding: blocked)
            }
            styles.onHintFrameChange = placeNotice
            placeNotice(styles.visibleHintFrame)
            obstacles.append(pinNotice.frame)
        }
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

        if isWaitingForCapture {
            if showsWaitingHint { drawShortcutHint() }
            if let sample = magnifierSample, let placement = magnifierPlacement {
                drawMagnifier(sample, placement: placement)
            }
        }

        guard let selection else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: selection).addClip()
        NSImage(cgImage: image, size: bounds.size).draw(in: bounds)
        NSGraphicsContext.restoreGraphicsState()
        drawSelectionBorder(in: selection)
    }

    private var acceptsMagnifierInput: Bool {
        magnifierMode != .hidden && selection == nil && !showsRegionToolbar && !isSelectionSizeDisabled
            && previewImage == nil && selectedWindowRects.isEmpty && windowSelectionMessage == nil
            && !waitingForPin && scrollCapture == nil
    }

    var isWaitingForCapture: Bool { magnifierVisible && acceptsMagnifierInput }

    var magnifierColorHex: String? { isWaitingForCapture ? magnifierSample?.colorHex : nil }

    func updateWaitingState(hasSelection: Bool, selectingMultiple: Bool) {
        if hasSelection || windowSelectionMessage != nil {
            magnifierMode = .hidden
        } else {
            magnifierMode = selectingMultiple ? .emptyShift : .visible
        }
        showsWaitingHint = magnifierVisible
    }

    static func refreshMagnifier(in targets: [(SelectionOverlayView, CGPoint)]) -> SelectionOverlayView? {
        var active: SelectionOverlayView?
        for (view, point) in targets {
            // Shift hides the lens before the plus key arrives. Route that
            // zoom to the pointer display without revealing or sampling it.
            if view.magnifierMode == .emptyShift {
                if view.acceptsMagnifierInput && NSMouseInRect(point, view.bounds, view.isFlipped) { active = view }
            } else if view.updateMagnifier(at: point) {
                active = view
            }
        }
        return active
    }

    private static var hintSize: CGSize {
        let chinese = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true
        return CGSize(width: chinese ? 200 : 312, height: 96)
    }

    static func shortcutHintLayout(bounds: CGRect, avoiding lens: CGRect? = nil) -> ShortcutHintLayout? {
        let area = bounds.insetBy(dx: 14, dy: 14)
        let scale = min(1, area.width / hintSize.width, area.height / hintSize.height)
        guard scale >= 0.65 else { return nil }
        let size = CGSize(width: hintSize.width * scale, height: hintSize.height * scale)
        let frames = [area.minY, area.maxY - size.height].flatMap { y in
            [area.minX, area.maxX - size.width].map { x in CGRect(origin: CGPoint(x: x, y: y), size: size) }
        }
        guard let frame = frames.first(where: { !$0.intersects(lens ?? .null) }) else { return nil }
        return ShortcutHintLayout(textRect: frame.insetBy(dx: 10 * scale, dy: 10 * scale), backgroundRect: frame)
    }

    private func drawShortcutHint() {
        guard let layout = Self.shortcutHintLayout(bounds: bounds, avoiding: magnifierPlacement?.frame) else { return }
        let scale = layout.backgroundRect.height / Self.hintSize.height
        NSColor.black.setFill()
        NSBezierPath(roundedRect: layout.backgroundRect, xRadius: 3 * scale, yRadius: 3 * scale).fill()
        let lines = String(localized: "capture.shortcut.hint").components(separatedBy: "\n")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 16 * scale),
            .foregroundColor: NSColor(white: 245 / 255, alpha: 1)
        ]
        for (index, line) in lines.enumerated() {
            let row = CGRect(x: layout.textRect.minX, y: layout.textRect.maxY - CGFloat(index + 1) * 19 * scale,
                             width: layout.textRect.width, height: 19 * scale)
            (line as NSString).draw(in: row, withAttributes: attributes)
        }
    }

    private func drawMagnifier(_ sample: MagnifierSampler.Sample, placement: MagnifierPlacement) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.saveGState()
        defer { c.restoreGState() }
        c.clip(to: placement.frame)
        let lens = placement.lens
        let blue = NSColor(srgbRed: 0, green: 119 / 255, blue: 246 / 255, alpha: 1)
        let dark = NSColor(white: 34 / 255, alpha: 1)
        c.setFillColor(dark.cgColor)
        c.fill(lens)
        c.interpolationQuality = .none
        c.draw(sample.patch, in: sample.patchFrame(in: lens, zoom: magnifierZoom))
        c.setStrokeColor(blue.cgColor)
        c.stroke(lens.insetBy(dx: 1, dy: 1), width: 2)
        let center = CGRect(x: lens.midX - 2, y: lens.midY - 2, width: 4, height: 4)
        c.setFillColor(blue.withAlphaComponent(0.12).cgColor)
        for edge in [lens.minX + 1, center.maxX] {
            c.fill(CGRect(x: edge, y: center.minY, width: 61, height: 4))
        }
        for edge in [lens.minY + 1, center.maxY] {
            c.fill(CGRect(x: center.minX, y: edge, width: 4, height: 61))
        }
        c.stroke(center.insetBy(dx: 0.25, dy: 0.25), width: 0.5)
        guard let hex = sample.colorHex else { return }
        let label = "\(hex.prefix(3)) \(hex.dropFirst(3).prefix(2)) \(hex.suffix(2))" as NSString
        let badge = CGRect(x: lens.minX + 1, y: lens.minY + 1, width: 50, height: 14)
        c.setFillColor(dark.cgColor)
        c.fill(badge)
        c.stroke(badge.insetBy(dx: 0.5, dy: 0.5), width: 1)
        let font = NSFont.systemFont(ofSize: 10)
        let size = label.size(withAttributes: [.font: font])
        let factor = min(1, 48 / size.width, 12 / size.height)
        let origin = CGPoint(x: badge.midX - size.width * factor / 2, y: badge.midY - size.height * factor / 2)
        label.draw(at: origin, withAttributes: [.font: NSFont.systemFont(ofSize: 10 * factor), .foregroundColor: NSColor.white])
    }

#if DEBUG
    static func validateShortcutHintLayout() {
        assert(shortcutHintLayout(bounds: CGRect(x: 0, y: 0, width: 25, height: 29)) == nil)
        assert(shortcutHintLayout(bounds: CGRect(x: 0, y: 0, width: 240, height: 180)) != nil)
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
            if isWaitingForCapture || (modifiers == .shift && acceptsMagnifierInput) { onZoomIn() }
        case 27 where modifiers.isEmpty:
            if isWaitingForCapture { onZoomOut() }
        case 8 where modifiers.isEmpty:
            if isWaitingForCapture { onCopyColor() }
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

    @discardableResult
    func updateMagnifier(at point: CGPoint) -> Bool {
        guard isWaitingForCapture, let magnifierSampler else { return false }
        magnifierSample = magnifierSampler.sample(at: point, in: bounds, zoom: magnifierZoom)
        magnifierPointer = magnifierSample == nil ? nil : point
        magnifierPlacement = magnifierSample.flatMap { _ in
            MagnifierPlacement(pointer: point, canvas: bounds, selection: selection)
        }
        needsDisplay = true
        return magnifierSample != nil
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
        if let magnifierPointer { updateMagnifier(at: magnifierPointer) }
    }

    func setMagnifierVisible(_ visible: Bool) {
        magnifierMode = visible ? .visible : .hidden
    }

    @MainActor
    func copyMagnifierColor(to pasteboard: NSPasteboard) -> Bool {
        MagnifierSampler.copyColor(magnifierColorHex, to: pasteboard)
    }
}
