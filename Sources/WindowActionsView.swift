import AppKit

/// The window compositor has already chosen every output pixel. Only the
/// viewport changes here. There is no region selection to resize or remember.
@MainActor
final class WindowActionsView: NSView {
    let canvas = EditorCanvas()
    private let onOutput: (ShotToolbarOutput) -> Void
    private let onCancel: () -> Void
    private lazy var toolbar = ShotToolbar(contents: .regionActions) { [weak self] in self?.perform($0) }
    private lazy var styles = ShapeStyleControls(compact: true) { [weak self] in self?.canvas.setStyle($0) }

    init(document: EditorDocument, clipboard: NSPasteboard,
         onOutput: @escaping (ShotToolbarOutput) -> Void, onCancel: @escaping () -> Void) {
        self.onOutput = onOutput
        self.onCancel = onCancel
        super.init(frame: .zero)
        canvas.embedded = true
        canvas.toolActive = false
        canvas.document = document
        canvas.textBoard = clipboard
        canvas.setAccessibilityElement(true)
        canvas.setAccessibilityRole(.image)
        canvas.setAccessibilityLabel(String(localized: "capture.window.canvas"))
        canvas.onAction = { [weak self] in self?.perform($0) }
        canvas.onChange = { [weak self] in self?.updateToolbar() }
        styles.tracking = { [weak self] in
            self?.canvas.styleTracking($0)
            self?.updateToolbar()
        }
        addSubview(canvas)
        addSubview(toolbar)
        addSubview(styles)
        updateToolbar()
    }

    required init?(coder: NSCoder) { nil }

    func editorSource(sessionID: UUID) throws -> EditorSource {
        guard let document = canvas.document else { throw AnnotationHandoff.ValidationError.invalidImageSize }
        return try EditorSource(sessionID: sessionID, image: document.image, markup: document.markup,
                                scale: document.scale, draft: canvas.pendingText, mosaic: document.mosaic)
    }

    override func layout() {
        super.layout()
        let visible: CGRect
        if let window, let screen = window.screen {
            visible = convert(window.convertFromScreen(screen.visibleFrame), from: nil).intersection(bounds)
        } else {
            visible = bounds
        }
        layoutControls(in: visible)
    }

    func layoutControls(in visible: CGRect) {
        guard !visible.isEmpty, let document = canvas.document else { return }
        let bar = toolbar.preferredSize
        let style = styles.intrinsicContentSize
        // Reserve the palette even before choosing a tool. The image must
        // stay centered and stationary as controls appear and disappear.
        let margin: CGFloat = 12
        let paletteHeight = style.height + 6 // Include the compact panel's pointer.
        let rail = margin + paletteHeight + 7 + bar.height + 8
        let scale = min(1, visible.width / (bar.width + 2 * margin), visible.height / (3 * rail))
        let space = visible.insetBy(dx: margin * scale, dy: rail * scale)
        let zoom = min(1 / document.scale, space.width / document.size.width, space.height / document.size.height)
        let size = CGSize(width: document.size.width * zoom, height: document.size.height * zoom)
        canvas.frame = CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                              width: size.width, height: size.height)
        toolbar.frame = CGRect(x: visible.midX - bar.width * scale / 2,
                               y: canvas.frame.minY - (bar.height + 8) * scale,
                               width: bar.width * scale, height: bar.height * scale)
        toolbar.bounds.size = bar
        if let tool = canvas.selectedTool, let anchor = toolbar.centerX(for: tool) {
            // Place the palette in the toolbar's unscaled coordinates so
            // the pointer stays aligned even on a narrow display.
            let native = CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)
            let frame = toolbar.frame.applying(native)
            styles.placeCompact(beside: frame, anchorX: frame.minX + anchor, in: visible.applying(native))
            let palette = styles.frame
            styles.frame = palette.applying(CGAffineTransform(scaleX: scale, y: scale))
            styles.bounds.size = palette.size
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.78).setFill()
        dirtyRect.fill(using: .copy)
        guard let image = canvas.document?.image, let context = NSGraphicsContext.current?.cgContext else { return }
        context.draw(image, in: canvas.frame)
        context.setStrokeColor(NSColor.white.cgColor)
        context.stroke(canvas.frame.insetBy(dx: -1, dy: -1), width: 2)
    }

    override func mouseDown(with event: NSEvent) {
        if canvas.finishText() { window?.makeFirstResponder(canvas) }
    }

    private func updateToolbar() {
        guard let document = canvas.document else { return }
        let composing = canvas.textInput?.hasMarkedText() == true
        let idle = !canvas.drawing && !canvas.adjustingStyle
        let nextStep = document.markup.nextStepNumber ?? Int.max
        styles.update(canvas.currentStyle, tool: document.markup.tool,
                      number: document.markup.selectedStep?.step?.number ?? nextStep)
        styles.isHidden = !canvas.toolActive
        toolbar.update(state: ShotToolbarState(selectedTool: canvas.selectedTool, nextStep: nextStep,
                                               canUndo: idle && !composing && (canvas.dirtyText || document.canUndo),
                                               canRedo: idle && !composing && !canvas.dirtyText && document.canRedo,
                                               canOutput: idle))
        needsLayout = true
    }

    private func perform(_ action: ShotToolbarAction) {
        guard window?.attachedSheet == nil else { return }
        if action == .cancel { onCancel(); return }
        guard !canvas.drawing, !canvas.adjustingStyle else { return }
        // The editor takes the confirmed draft and its selection in place.
        // A raster output instead needs the draft committed to the document.
        if action == .output(.editor) { onOutput(.editor); return }
        guard action != .pin, action != .scroll, !(action == .redo && canvas.dirtyText), canvas.finishText() else { return }
        switch action {
        case .tool(let tool): canvas.select(tool)
        case .undo: canvas.document?.undo()
        case .redo: canvas.document?.redo()
        case .output(let output): onOutput(output); return
        case .pin, .scroll, .cancel: return
        }
        window?.makeFirstResponder(canvas)
        updateToolbar()
    }
}
