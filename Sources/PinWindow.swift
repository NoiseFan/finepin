import AppKit

@MainActor
final class PinWindow: NSPanel, PinControlActions {
    private let playback: PinPlayback
    var document: EditorDocument { playback.current.document }
    let source: PinSource?
    var mode: PinMode { playback.mode }
    var onStartLive: ((PinWindow) -> Void)?
    var waitingForLive: Bool { playback.waiting }
    private(set) var placement: PinPlacement
    var onEdit: ((PinWindow) -> Void)?
    var onDismiss: ((PinWindow) -> Void)?
    var editing: Bool { playback.editing }
    private var hover = false
    private var dragFraction: CGPoint?
    private var pinchAnchor: CGPoint?
    private var pinch = PinZoomAccumulator()
    private var wheel = PinZoomAccumulator()
    private lazy var controls = PinControls(owner: self)
    private var detached: NSPanel?
    private var imageView: PinSurface { contentView as! PinSurface }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    convenience init?(document: EditorDocument, placement: PinPlacement, screen: NSScreen) {
        guard let frame = PinFrame(document) else { return nil }
        self.init(frame: frame, placement: placement, screen: screen, source: nil)
    }

    init(frame: PinFrame, placement: PinPlacement, screen: NSScreen, source: PinSource?) {
        self.placement = placement
        self.source = source
        playback = PinPlayback(frame: frame)
        super.init(contentRect: placement.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        identifier = NSUserInterfaceItemIdentifier("pin.window")
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        contentView = PinSurface(image: frame.preview)
        playback.onDisplay = { [weak self] next in
            self?.imageView.image = next.preview
            self?.imageView.toolTip = nil
            self?.imageView.displayIfNeeded()
        }
        playback.onFailure = { [weak self] in
            self?.imageView.toolTip = String(localized: "pin.live.stopped")
            NSSound.beep()
        }
        initialFirstResponder = imageView
        imageView.setAccessibilityLabel(String(localized: "pin.preview"))
        controls.alphaValue = 0
        applyPlacement(in: screen.visibleFrame)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                                                name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    var captureWindowIDs: Set<CGWindowID> {
        [self, detached].compactMap { $0 }.reduce(into: Set<CGWindowID>()) { result, window in
            if window.isVisible, window.windowNumber > 0 { result.insert(CGWindowID(window.windowNumber)) }
        }
    }

    func present() -> Bool {
        orderFrontRegardless()
        return isVisible
    }

    @objc func closePin() { close() }
    @objc func editPin() { if !editing { onEdit?(self) } }

    func beginEditing() {
        playback.beginEditing()
        controls.edit.isEnabled = false
    }

    func restore() {
        playback.resume()
        controls.edit.isEnabled = true
        orderFrontRegardless()
        checkHoverAfterExit()
    }

    override func close() {
        playback.freeze()
        onStartLive = nil
        NotificationCenter.default.removeObserver(self)
        if let detached {
            removeChildWindow(detached)
            detached.orderOut(nil)
            self.detached = nil
        }
        super.close()
        let callback = onDismiss
        onEdit = nil
        onDismiss = nil
        callback?(self)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.keyCode == 13 {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { return }
        if event.keyCode == 17, event.modifierFlags.intersection([.control, .command, .option, .shift]).isEmpty {
            if !event.isARepeat { editPin() }
            return
        }
        if !performKeyEquivalent(with: event) { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) {}

    func actionMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
            return item
        }
        _ = add(String(localized: "pin.close"), #selector(closePin), "w")
        let unpin = add(String(localized: "pin.edit"), #selector(editPin), "t")
        unpin.keyEquivalentModifierMask = []
        menu.addItem(.separator())
        for step in [5, 10, 15] {
            let item = add("\(step * 10)%", #selector(preset(_:)))
            item.tag = step
            item.state = step == placement.step ? .on : .off
        }
        if source != nil {
            menu.addItem(.separator())
            for choice in PinMode.allCases {
                let item = add(choice.title, #selector(changeMode(_:)))
                item.representedObject = choice.rawValue
                item.state = mode == choice ? .on : .off
            }
        }
        return menu
    }

    @objc private func changeMode(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let choice = PinMode(rawValue: raw),
              isVisible, !editing else { return }
        switch choice {
        case .still: playback.freeze()
        case .live: if mode == .still && !waitingForLive { onStartLive?(self) }
        }
    }

    func attach(_ live: LivePinSession) { playback.attach(live) }

    @objc private func preset(_ sender: NSMenuItem) {
        changeScale(to: sender.tag, at: CGPoint(x: frame.midX, y: frame.midY), continuous: false)
    }

    func startDrag(at point: CGPoint) {
        guard !editing else { return }
        makeKeyAndOrderFront(nil)
        makeFirstResponder(imageView)
        dragFraction = CGPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height)
        wheel.reset()
        pinchAnchor = nil
    }

    func drag(to point: CGPoint) {
        guard let dragFraction, let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? screen else { return }
        placement.move(pointer: point, fraction: dragFraction, in: screen.visibleFrame)
        applyPlacement(in: screen.visibleFrame)
    }

    func finishDrag() {
        dragFraction = nil
        checkHoverAfterExit()
    }

    func scroll(_ delta: CGFloat, precise: Bool, begin: Bool, anchor: CGPoint) {
        guard dragFraction == nil, !editing else { return }
        if begin || !precise { wheel.reset() }
        let steps = precise ? wheel.consume(delta / 15) : Int(delta.rounded(.awayFromZero))
        guard steps != 0 else { return }
        changeScale(to: placement.step + steps, at: anchor, continuous: precise)
    }

    // Gesture event locations aren't guaranteed mouse locations. Capture the
    // initial pointer in screen coordinates, and keep it until the gesture ends.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .magnify {
            magnify(by: event.magnification, phase: event.phase, pointer: NSEvent.mouseLocation)
            return
        }
        super.sendEvent(event)
    }

    func magnify(by delta: CGFloat, phase: NSEvent.Phase, pointer: CGPoint) {
        guard dragFraction == nil, !editing else { return }
        if phase == .began || (phase.isEmpty && pinchAnchor == nil) {
            pinch.reset()
            pinchAnchor = frame.contains(pointer) ? pointer : nil
        }
        defer { if phase == .ended || phase == .cancelled { pinchAnchor = nil } }
        guard let pinchAnchor, phase != .cancelled else { return }
        let steps = pinch.consume(delta * 10)
        if steps != 0 { changeScale(to: placement.step + steps, at: pinchAnchor, continuous: true) }
    }

    private func changeScale(to step: Int, at anchor: CGPoint, continuous: Bool) {
        guard let visible = screen?.visibleFrame, dragFraction == nil, !editing else { return }
        placement.zoom(to: step, anchor: anchor, in: visible, continuous: continuous)
        applyPlacement(in: visible)
        setHovered(frame.contains(NSEvent.mouseLocation))
    }

    @objc private func screenChanged() {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
        placement.fit(in: visible)
        applyPlacement(in: visible)
    }

    private func applyPlacement(in visible: CGRect) {
        setFrame(placement.frame, display: true)
        placement.recordDisplayedFrame(frame)
        arrangeControls(in: visible)
    }

    func setHovered(_ value: Bool) {
        guard dragFraction == nil else { return }
        hover = value
        let show = hover && placement.showsControls
        if show, let detached, !detached.isVisible, isVisible { detached.orderFrontRegardless() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            controls.animator().alphaValue = show ? 1 : 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.hover || !self.placement.showsControls else { return }
                self.detached?.orderOut(nil)
            }
        }
    }

    func checkHoverAfterExit() {
        let point = NSEvent.mouseLocation
        setHovered(frame.contains(point) || detached?.frame.contains(point) == true)
    }

    private func arrangeControls(in visible: CGRect) {
        let row = placement.detachedRow(in: visible)
        if let row {
            if detached == nil {
                let panel = NSPanel(contentRect: row, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.hasShadow = false
                panel.hidesOnDeactivate = false
                panel.isReleasedWhenClosed = false
                panel.level = .floating
                detached = panel
                addChildWindow(panel, ordered: .above)
                panel.contentView = controls
            }
            detached?.setFrame(row, display: true)
            if !hover { detached?.orderOut(nil) }
        } else {
            if let detached {
                removeChildWindow(detached)
                detached.orderOut(nil)
                detached.contentView = nil
                self.detached = nil
            }
            if controls.superview !== imageView { imageView.addSubview(controls) }
            controls.frame = imageView.bounds
        }
        controls.arrange(percent: placement.percent, detached: row != nil)
        controls.isHidden = !placement.showsControls
    }
}

@MainActor
final class PinSurface: NSView {
    var image: CGImage { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    private var pin: PinWindow? { window as? PinWindow }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(image: CGImage) {
        self.image = image
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.cgContext.draw(image, in: bounds)
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { pin?.setHovered(true) }
    override func mouseExited(with event: NSEvent) { pin?.checkHoverAfterExit() }
    override func menu(for event: NSEvent) -> NSMenu? { pin?.actionMenu() }
    override func mouseDown(with event: NSEvent) {
        guard let pin else { return }
        pin.startDrag(at: pin.convertPoint(toScreen: event.locationInWindow))
    }
    override func mouseDragged(with event: NSEvent) {
        // Polling the global pointer can read a different position from
        // the drag event being delivered. Use one coordinate source throughout.
        guard let pin else { return }
        pin.drag(to: pin.convertPoint(toScreen: event.locationInWindow))
    }
    override func mouseUp(with event: NSEvent) { pin?.finishDrag() }
    override func scrollWheel(with event: NSEvent) {
        guard let window, event.momentumPhase.isEmpty else { return }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.deltaY
        pin?.scroll(delta, precise: event.hasPreciseScrollingDeltas, begin: event.phase == .began,
                    anchor: window.convertPoint(toScreen: event.locationInWindow))
    }
}
