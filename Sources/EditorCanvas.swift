import AppKit

@MainActor
final class EditorCanvas: NSView {
    var onAction: ((ShotToolbarAction) -> Void)?
    var onChange: (() -> Void)?
    var document: EditorDocument? { didSet { needsDisplay = true } }
    private var start: CGPoint?
    private var preview: CGRect?
    var drawing: Bool { start != nil }
    override var acceptsFirstResponder: Bool { true }

    var viewport: EditorViewport? {
        guard let document, bounds.width > 40, bounds.height > 40 else { return nil }
        return EditorViewport(pixels: document.size, in: bounds.insetBy(dx: 20, dy: 20))
    }

    override func resetCursorRects() {
        if let viewport { addCursorRect(viewport.frame, cursor: .crosshair) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill()
        dirtyRect.fill()
        guard let viewport, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: viewport.frame.minX, y: viewport.frame.minY)
        context.scaleBy(x: viewport.scale, y: viewport.scale)
        document?.draw(in: context, preview: preview)
        context.restoreGState()
    }

    override func mouseDown(with event: NSEvent) {
        guard let viewport, window?.attachedSheet == nil else { return }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        guard viewport.frame.contains(point) else { return }
        start = viewport.pixel(at: point)
        onChange?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, let viewport else { return }
        let point = viewport.pixel(at: convert(event.locationInWindow, from: nil))
        preview = CGRect(x: start.x, y: start.y, width: point.x - start.x, height: point.y - start.y).standardized
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        mouseDragged(with: event)
        if let preview, !preview.isEmpty { document?.append(preview) }
        cancelStroke()
    }

    func cancelStroke() {
        start = nil
        preview = nil
        needsDisplay = true
        onChange?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.attachedSheet == nil, window?.firstResponder === self else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch (event.keyCode, flags) {
        case (6, .command): onAction?(.undo)
        case (6, [.command, .shift]): onAction?(.redo)
        case (8, .command): onAction?(.output(.copy))
        case (1, .command): onAction?(.output(.save))
        case (1, [.command, .shift]): onAction?(.output(.saveAs))
        case (13, .command): onAction?(.cancel)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53:
            if drawing { cancelStroke() } else { onAction?(.cancel) }
        case 36, 76: onAction?(.output(.copy))
        default: super.keyDown(with: event)
        }
    }
}
