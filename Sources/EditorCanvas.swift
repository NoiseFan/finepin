import AppKit

@MainActor
final class EditorCanvas: NSView {
    var onAction: ((ShotToolbarAction) -> Void)?
    var onChange: (() -> Void)?
    var document: EditorDocument? { didSet { needsDisplay = true } }
    var embedded = false
    private(set) var toolActive = true
    var selectedTool: ShotToolbarTool? {
        guard toolActive, let document else { return nil }
        return document.markup.tool == .arrow ? .arrow : .rectangle
    }

    func select(_ tool: ShotToolbarTool) {
        guard tool == .rectangle || tool == .arrow else { return }
        cancelStroke()
        toolActive = tool != selectedTool
        document?.markup.tool = tool == .arrow ? .arrow : .rectangle
        document?.markup.selected = nil
        window?.invalidateCursorRects(for: self)
        onChange?()
    }

    private var gesture: ShapeGesture?
    var drawing: Bool { gesture != nil }
    override var acceptsFirstResponder: Bool { true }

    var viewport: EditorViewport? {
        let inset: CGFloat = embedded ? 0 : 20
        guard let document, bounds.width > inset * 2, bounds.height > inset * 2 else { return nil }
        return EditorViewport(pixels: document.size, in: bounds.insetBy(dx: inset, dy: inset))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        if let viewport { addCursorRect(viewport.frame, cursor: toolActive ? .crosshair : .arrow) }
    }

    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseMoved, .inVisibleRect],
                                  owner: self)
        tracking = area
        addTrackingArea(area)
        super.updateTrackingAreas()
    }

    override func mouseMoved(with event: NSEvent) {
        guard !drawing, let viewport else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard viewport.frame.contains(point) else { return }
        switch document?.markup.hit(at: viewport.pixel(at: point), scale: viewport.scale, imageSize: document?.size) {
        case .move: NSCursor.openHand.set()
        case .resize(_, .rectangle(.left)), .resize(_, .rectangle(.right)): NSCursor.resizeLeftRight.set()
        case .resize(_, .rectangle(.top)), .resize(_, .rectangle(.bottom)): NSCursor.resizeUpDown.set()
        case .resize: NSCursor.crosshair.set()
        default: (toolActive ? NSCursor.crosshair : NSCursor.arrow).set()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if embedded && !toolActive, let viewport {
            let pixel = viewport.pixel(at: convert(point, from: superview))
            if document?.markup.hit(at: pixel, scale: viewport.scale, imageSize: document?.size) == nil { return nil }
        }
        return hit
    }

    override func draw(_ dirtyRect: NSRect) {
        if !embedded {
            NSColor.underPageBackgroundColor.setFill()
            dirtyRect.fill()
        }
        guard let viewport, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: viewport.frame.minX, y: viewport.frame.minY)
        context.scaleBy(x: viewport.scale, y: viewport.scale)
        document?.draw(in: context, gesture: gesture, selectionScale: viewport.scale, includeImage: !embedded)
        context.restoreGState()
    }

    override func mouseDown(with event: NSEvent) {
        guard let viewport, window?.attachedSheet == nil, document != nil else { return }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        guard viewport.frame.contains(point) else { return }
        let size = document!.size
        gesture = ShapeGesture(at: viewport.pixel(at: point), scale: viewport.scale,
                                   markup: &document!.markup, canCreate: toolActive, imageSize: size)
        onChange?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard drawing, let viewport, let document else { return }
        let point = viewport.pixel(at: convert(event.locationInWindow, from: nil))
        gesture?.update(to: point, shift: event.modifierFlags.contains(.shift), markup: document.markup)
        needsDisplay = true
    }

    override func flagsChanged(with event: NSEvent) {
        guard let point = gesture?.last, let document else { return }
        gesture?.update(to: point, shift: event.modifierFlags.contains(.shift), markup: document.markup)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard drawing, document != nil else { return }
        mouseDragged(with: event)
        gesture?.commit(to: &document!.markup)
        cancelStroke()
    }

    func cancelStroke() {
        gesture = nil
        needsDisplay = true
        onChange?()
    }

    func deleteSelection() {
        cancelStroke()
        document?.markup.deleteSelection()
        onChange?()
    }

    func setStyle(_ style: ShapeStyle) {
        guard !drawing, window?.attachedSheet == nil else { return }
        document?.markup.style = style
        window?.makeFirstResponder(self)
        onChange?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.attachedSheet == nil, window?.firstResponder === self else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch (event.keyCode, flags) {
        case (6, .command): onAction?(.undo)
        case (6, [.command, .shift]): onAction?(.redo)
        case (8, .command): onAction?(.output(.copy))
        case (1, .command): onAction?(.output(embedded ? .saveAs : .save))
        case (1, [.command, .shift]): onAction?(.output(.saveAs))
        case (31, .command) where embedded: onAction?(.output(.editor))
        case (13, .command): onAction?(.cancel)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard window?.attachedSheet == nil else { return }
        switch event.keyCode {
        case 53:
            if drawing { cancelStroke() } else { onAction?(.cancel) }
        case 51, 117: deleteSelection()
        case 36, 76: onAction?(.output(.copy))
        default:
            if !performKeyEquivalent(with: event) { super.keyDown(with: event) }
        }
    }
}
