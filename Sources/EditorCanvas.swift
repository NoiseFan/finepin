import AppKit

@MainActor
final class EditorCanvas: NSView {
    var onAction: ((ShotToolbarAction) -> Void)?
    var onChange: (() -> Void)?
    var document: EditorDocument? { didSet { needsDisplay = true } }
    var embedded = false
    var canvasBackground = NSColor.underPageBackgroundColor
    var toolActive = true
    var textInput: AnnotationTextView?
    var stepBubble: StepBubble?
    var beforeTextCommit: (() -> Void)?
    var textBoard = NSPasteboard.general
    var textPreview: ShapeStyle?
    var highlightPreview: ShapeStyle?
    var adjustingStyle = false
    private var pendingTextTap: Int?

    var selectedTool: ShotToolbarTool? {
        guard toolActive, let document else { return nil }
        switch document.markup.tool {
        case .ellipse: return .circle
        case .mosaic: return .mosaic
        case .regionHighlight: return .regionHighlight
        case .stepNumber: return .number
        case .text: return .text
        case .line: return .line
        case .arrow: return .arrow
        case .pen: return .pen
        case .highlighter: return .highlighter
        default: return .rectangle
        }
    }

    func select(_ tool: ShotToolbarTool) {
        guard let selected = tool.annotationTool, finishText() else { return }
        cancelStroke()
        toolActive = tool != selectedTool
        document?.markup.tool = selected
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

    override func layout() {
        super.layout()
        layoutText()
    }

    private var drawingCursor: NSCursor { selectedTool == .text ? .iBeam : (toolActive ? .crosshair : .arrow) }

    override func resetCursorRects() {
        if let viewport { addCursorRect(viewport.frame, cursor: drawingCursor) }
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
        switch document?.markup.hit(at: viewport.pixel(at: point), scale: viewport.scale, imageSize: document?.size, toolActive: toolActive) {
        case .move(let i):
            if document?.markup.marks[i].text != nil { NSCursor.iBeam.set() } else { NSCursor.openHand.set() }
        case .resize(_, .rectangle(.left)), .resize(_, .rectangle(.right)): NSCursor.resizeLeftRight.set()
        case .resize(_, .rectangle(.top)), .resize(_, .rectangle(.bottom)): NSCursor.resizeUpDown.set()
        case .resize: NSCursor.crosshair.set()
        default: drawingCursor.set()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if embedded && !toolActive, let viewport {
            let pixel = viewport.pixel(at: convert(point, from: superview))
            if document?.markup.hit(at: pixel, scale: viewport.scale, imageSize: document?.size, toolActive: toolActive) == nil { return nil }
        }
        return hit
    }

    override func draw(_ dirtyRect: NSRect) {
        if !embedded {
            canvasBackground.setFill()
            dirtyRect.fill()
        }
        guard let viewport, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: viewport.frame.minX, y: viewport.frame.minY)
        context.scaleBy(x: viewport.scale, y: viewport.scale)
        // The canvas draws the same padded guide for selected and editable text.
        let shapeScale = document?.markup.selectedText == nil ? viewport.scale : nil
        let border = document?.markup.selectedHighlight == nil ? nil : highlightPreview
        document?.draw(in: context, gesture: gesture, selectionScale: shapeScale, includeImage: !embedded,
                       editingID: textInput?.originalID, stylePreview: textPreview ?? border)
        context.restoreGState()
        drawTextGuide(in: context, viewport: viewport)
        if embedded, let overlay = superview as? SelectionOverlayView {
            overlay.drawSelectionHandles(in: bounds)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard !drawing, viewport != nil, window?.attachedSheet == nil, finishText() else { return }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        // Committing text can replace or close the document through onChange.
        guard let viewport, viewport.frame.contains(point), var current = document else { return }
        let pixel = viewport.pixel(at: point)
        let size = current.size
        let hit = current.markup.hit(at: pixel, scale: viewport.scale, imageSize: size, toolActive: toolActive)
        if let index = hit?.index, current.markup.marks[index].step != nil, event.clickCount >= 2 {
            document?.markup.selected = index
            beginStep()
            return
        }
        if let index = hit?.index, current.markup.marks[index].text != nil, selectedTool != .number {
            if event.clickCount >= 2 || selectedTool == .text || !toolActive {
                chooseText(index, editAt: event.clickCount >= 2 ? event.locationInWindow : nil)
                return
            }
            pendingTextTap = index
        } else if selectedTool == .text, hit == nil {
            document?.markup.selected = nil
            beginText(PendingText(originalID: nil, origin: pixel, content: "",
                                  selection: NSRange(location: 0, length: 0), style: current.markup.style))
            return
        }
        let canCreate = toolActive && selectedTool != .text
        gesture = ShapeGesture(at: pixel, scale: viewport.scale, markup: &current.markup,
                               canCreate: canCreate, imageSize: size, overText: pendingTextTap != nil,
                               toolActive: toolActive, captureScale: current.scale)
        document = current
        onChange?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard drawing, let viewport, let document else { return }
        let point = viewport.pixel(at: convert(event.locationInWindow, from: nil),
                                   clamped: gesture?.needsUnclampedPointer != true)
        gesture?.update(to: point, shift: event.modifierFlags.contains(.shift), markup: document.markup)
        needsDisplay = true
    }

    override func flagsChanged(with event: NSEvent) {
        guard let point = gesture?.last, let document else { return }
        gesture?.update(to: point, shift: event.modifierFlags.contains(.shift), markup: document.markup)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard drawing, var current = document else { return }
        mouseDragged(with: event)
        if let index = pendingTextTap, gesture?.preview == nil {
            cancelStroke()
            chooseText(index, editAt: nil)
        } else {
            let placed = gesture?.placesStep == true
            let committed = gesture?.commit(to: &current.markup, source: current.mosaic)
            document = current
            cancelStroke()
            if placed, committed == true { beginStep() }
            if committed == false, let window {
                let alert = NSAlert()
                alert.messageText = String(localized: "mosaic.render.failure")
                alert.beginSheetModal(for: window)
            }
        }
    }

    func cancelStroke() {
        gesture = nil
        highlightPreview = nil
        pendingTextTap = nil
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
        if selectedTool == .number {
            document?.markup.setStepColor(style.rgb)
            if let input = textInput, input.isStep { input.style = currentStyle }
            window?.makeFirstResponder(inputTarget)
            onChange?()
        } else if selectedTool == .text {
            setTextStyle(style)
        } else if selectedTool == .regionHighlight {
            guard style.validHighlight else { return }
            if adjustingStyle {
                highlightPreview = style
                needsDisplay = true
            } else {
                document?.markup.setHighlightStyle(style)
            }
            window?.makeFirstResponder(self)
            onChange?()
        } else {
            document?.markup.style = style
            window?.makeFirstResponder(self)
            onChange?()
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let textInput { return textInput.performKeyEquivalent(with: event) }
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
        case 17 where embedded && !event.isARepeat && textInput == nil && !adjustingStyle
            && event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock).isEmpty:
            onAction?(.pin)
        case 51, 117: deleteSelection()
        case 36, 76: onAction?(.output(.copy))
        default:
            if !performKeyEquivalent(with: event) { super.keyDown(with: event) }
        }
    }
}
