import AppKit

extension EditorCanvas {
    var inputTarget: NSView { textInput ?? self }
    var pendingText: PendingText? { textInput?.confirmed }
    var dirtyText: Bool {
        guard let document, let pendingText else { return false }
        return document.markup.hasChanges(pendingText, scale: document.scale)
    }
    var currentStyle: ShapeStyle {
        guard let markup = document?.markup else { return ShapeStyle() }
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
        addSubview(input)
        layoutText()
        window?.makeFirstResponder(input)
        input.setSelectedRange(draft.selection)
        onChange?()
    }

    func layoutText() {
        guard let input = textInput, let viewport, let document else { return }
        input.configure(scale: viewport.scale * document.scale)
        let size = TextLayout(content: input.string, style: input.style, captureScale: document.scale).size
        let x = viewport.frame.minX + input.anchor.x * viewport.scale
        let top = viewport.frame.maxY - input.anchor.y * viewport.scale
        let width = min(viewport.frame.maxX - x, size.width * viewport.scale)
        let height = min(top - viewport.frame.minY, size.height * viewport.scale)
        let frame = CGRect(x: x, y: top - height, width: width, height: height)
        if input.frame != frame { input.frame = frame }
        needsDisplay = true
    }

    @discardableResult
    func finishText() -> Bool {
        guard let input = textInput, let scale = document?.scale else { return true }
        guard !input.hasMarkedText() else { return false }
        beforeTextCommit?()
        let draft = input.confirmed
        textInput = nil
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
        if !tracking, let style = textPreview {
            textPreview = nil
            setTextStyle(style)
        }
    }
}
