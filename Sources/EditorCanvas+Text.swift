import AppKit
import CoreText

private struct TextGuide {
    static let padding = CGSize(width: 11, height: 6)
    let frame: CGRect

    init(origin: CGPoint, content: String, style: ShapeStyle, scale: CGFloat, viewport: EditorViewport) {
        // The system font uses optical sizes. Allow for both the on-screen
        // glyph advance and the scaled original without changing either.
        let zoom = viewport.scale * scale
        let layout = TextLayout(content: content, style: style, captureScale: zoom)
        func advance(_ layout: TextLayout) -> CGFloat {
            layout.lines.reduce(0) { max($0, CTLineGetTypographicBounds($1, nil, nil, nil)) }
        }
        var width = advance(layout)
        var height = max(layout.size.height, CGFloat(layout.lines.count * style.width) * zoom * 1.2)
        if viewport.scale != 1 {
            let original = TextLayout(content: content, style: style, captureScale: scale)
            width = max(width, advance(original) * viewport.scale)
            height = max(height, original.size.height * viewport.scale)
        }
        let x = viewport.frame.minX + origin.x * viewport.scale
        let top = viewport.frame.maxY - origin.y * viewport.scale
        frame = CGRect(x: x, y: top - height, width: max(1, ceil(width)), height: height)
            .insetBy(dx: -Self.padding.width, dy: -Self.padding.height)
    }
}

extension EditorCanvas {
    var inputTarget: NSView { textInput ?? self }
    var pendingText: PendingText? { textInput?.confirmed }
    var dirtyText: Bool {
        guard let document, let pendingText else { return false }
        return document.markup.hasChanges(pendingText, scale: document.scale)
    }
    var currentStyle: ShapeStyle {
        guard let markup = document?.markup else { return ShapeStyle() }
        if selectedTool == .number { return markup.selectedStep?.style ?? markup.style }
        if selectedTool == .regionHighlight {
            return highlightPreview ?? markup.selectedHighlight?.style ?? markup.style
        }
        guard selectedTool == .text else { return markup.style }
        return textPreview ?? textInput?.style ?? markup.selectedText?.style ?? markup.style
    }

    func chooseText(_ index: Int, editAt location: CGPoint?) {
        guard let mark = document?.markup.marks[index], let text = mark.text else { return }
        toolActive = true
        document?.markup.tool = .text
        document?.markup.selected = index
        window?.invalidateCursorRects(for: self)
        if let location {
            beginText(PendingText(originalID: text.id, origin: text.origin, content: text.content,
                                  selection: NSRange(location: 0, length: 0), style: mark.style))
            if let textInput {
                let index = textInput.characterIndexForInsertion(at: textInput.convert(location, from: nil))
                textInput.setSelectedRange(NSRange(location: min(index, text.content.utf16.count), length: 0))
            }
        }
        onChange?()
    }

    func beginStep() {
        guard let mark = document?.markup.selectedStep, let step = mark.step else { return }
        toolActive = true
        document?.markup.tool = .stepNumber
        window?.invalidateCursorRects(for: self)
        beginText(PendingText(originalID: step.id, origin: step.center, content: step.comment,
                              selection: NSRange(location: step.comment.utf16.count, length: 0),
                              style: mark.style, isStep: true))
    }

    func beginText(_ draft: PendingText) {
        let input = AnnotationTextView(draft: draft)
        input.board = textBoard
        input.onChange = { [weak self] in
            self?.layoutText()
            self?.onChange?()
        }
        input.onFinish = { [weak self] in self?.finishText() }
        input.onHistory = { [weak self] in self?.onAction?($0) }
        textInput = input
        if input.isStep {
            let bubble = StepBubble(input: input)
            stepBubble = bubble
            addSubview(bubble)
        } else {
            addSubview(input)
        }
        layoutText()
        window?.makeFirstResponder(input)
        input.setSelectedRange(draft.selection)
        if input.isStep { input.scrollRangeToVisible(draft.selection) }
        onChange?()
    }

    func layoutText() {
        guard let input = textInput, let viewport, let document else { return }
        if let bubble = stepBubble, let step = document.markup.selectedStep?.step {
            let visible = visibleRect.intersection(viewport.frame)
            bubble.position(around: step, viewport: viewport, visible: visible.isEmpty ? viewport.frame : visible)
            return
        }
        input.configure(scale: viewport.scale * document.scale)
        let guide = TextGuide(origin: input.anchor, content: input.string, style: input.style,
                              scale: document.scale, viewport: viewport)
        input.place(in: guide.frame, padding: TextGuide.padding, clippedTo: viewport.frame)
        needsDisplay = true
    }

    func drawTextGuide(in context: CGContext, viewport: EditorViewport) {
        let frame: CGRect
        let style: ShapeStyle
        if let input = textInput {
            guard !input.isStep else { return }
            frame = input.guideFrame
            style = input.style
        } else if let selected = document?.markup.selectedText, let text = selected.text {
            style = textPreview ?? selected.style
            frame = TextGuide(origin: text.origin, content: text.content, style: style,
                              scale: text.scale, viewport: viewport).frame
        } else { return }
        guard !frame.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: viewport.frame)
        if let document {
            let masks = document.markup.mosaicsAboveSelection.map { rect in
                CGRect(x: viewport.frame.minX + rect.minX * viewport.scale,
                       y: viewport.frame.maxY - rect.maxY * viewport.scale,
                       width: rect.width * viewport.scale, height: rect.height * viewport.scale)
            }
            context.exclude(masks, from: viewport.frame)
        }
        context.setStrokeColor(style.color)
        context.setAlpha(0.5)
        context.setLineWidth(2)
        context.setLineDash(phase: 0, lengths: [1, 2])
        context.addPath(CGPath(roundedRect: frame.insetBy(dx: 1, dy: 1),
                               cornerWidth: 2, cornerHeight: 2, transform: nil))
        context.strokePath()
    }

    @discardableResult
    func finishText() -> Bool {
        guard let input = textInput, let scale = document?.scale else { return true }
        guard !input.hasMarkedText() else { return false }
        beforeTextCommit?()
        let draft = input.confirmed
        textInput = nil
        stepBubble?.removeFromSuperview()
        stepBubble = nil
        input.removeFromSuperview()
        document?.markup.commitText(draft, scale: scale)
        window?.makeFirstResponder(self)
        onChange?()
        return true
    }

    func setTextStyle(_ style: ShapeStyle) {
        guard let markup = document?.markup, (8...144).contains(style.width) else { return }
        let previous = currentStyle
        var temporary = markup.style
        if previous.width != style.width { temporary.width = style.width }
        if previous.rgb != style.rgb { temporary.rgb = style.rgb }
        document?.markup.style = temporary
        if let textInput {
            textInput.style = style
            layoutText()
        } else if let text = markup.selectedText?.text {
            if adjustingStyle {
                textPreview = style
                needsDisplay = true
            } else {
                document?.markup.commit(ShapeMark(text: text, style: style), replacing: markup.selected)
            }
        }
        window?.makeFirstResponder(inputTarget)
        onChange?()
    }

    func styleTracking(_ tracking: Bool) {
        adjustingStyle = tracking
        if !tracking, let style = highlightPreview {
            highlightPreview = nil
            if selectedTool == .regionHighlight { setStyle(style) }
        }
        if !tracking, let style = textPreview {
            textPreview = nil
            setTextStyle(style)
        }
    }
}
