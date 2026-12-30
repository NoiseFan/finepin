import AppKit

@main
@MainActor
struct ShotToolbarLayoutSmoke {
    static let board = NSPasteboard.withUniqueName()
    static let scale = CGFloat(Int(CommandLine.arguments[2])!)

    static func main() throws {
        defer { board.releaseGlobally() }
        let changeCount = board.changeCount
        let chinese = CommandLine.arguments.last == "(zh-Hans)"
        precondition(String(localized: "toolbar.save.desktop") == (chinese ? "保存到桌面" : "Save to Desktop"))
        print("Testing \(CommandLine.arguments.last!) at \(Int(scale))x")
        checkSharedControls()
        try checkOverlay()
        try checkPinEntry()
        precondition(board.changeCount == changeCount)
        checkActions()
    }

    static func checkSharedControls() {
        let toolbar = ShotToolbar(contents: .all(allowsScrolling: true)) { _ in }
        let size = toolbar.preferredSize
        let expectedButtonCount = ShotToolbarTool.allCases.count + 2 + 1 + 1 + ShotToolbarOutput.allCases.count
        let expected = ShotToolbarLayout.size(buttonCount: expectedButtonCount, dividerCount: 2)
        precondition(size.width == expected.width && size.height == expected.height)
        precondition(size.width > 20 * ShotToolbarLayout.buttonSide)
        precondition(size.width < 1_000)
        print("SHOT_TOOLBAR_LAYOUT_PASS width=\(Int(size.width)) height=\(Int(size.height))")

        let tools = ["tool.rectangle", "tool.circle", "tool.line", "tool.arrow", "tool.pen", "tool.highlighter", "tool.text", "tool.mosaic", "tool.regionHighlight", "tool.number"]
        let outputs = ["output.save", "output.saveAs", "output.copy"]
        let fixtures: [(ShotToolbar.Contents, CGFloat, [String])] = [
            (.editorActions, 666, tools + ["undo", "redo", "cancel"] + outputs),
            (.pinEditor, 541, tools + ["pin.again", "undo", "redo"]),
            (.pinOutputs, 136, outputs),
            (.scrollActions, 216, ["cancel", "output.editor", "scroll", "output.save", "output.copy"])
        ]
        for (contents, width, ids) in fixtures {
            let bar = ShotToolbar(contents: contents) { _ in preconditionFailure() }
            bar.frame.size = bar.preferredSize
            bar.layout()
            precondition(bar.bounds.size == CGSize(width: width, height: 44) && bar.layer?.cornerRadius == 12)
            let buttons = bar.subviews.compactMap { $0 as? NSButton }
            precondition(buttons.map { $0.accessibilityIdentifier() } == ids)
            precondition(buttons[1].frame.midX - buttons[0].frame.midX == 40)
            precondition(bar.subviews.filter { !($0 is NSButton) }.allSatisfy { $0.frame.height == 24 })
            if case .scrollActions = contents {
                precondition(buttons[2].contentTintColor == .controlAccentColor)
            }
        }
        print("SHOT_TOOLBAR_SHARED_PASS")
    }

    static func checkActions() {
        var actions: [ShotToolbarAction] = []
        let region = ShotToolbar(contents: .regionActions) { actions.append($0) }
        let buttons = region.subviews.compactMap { $0 as? NSButton }
        precondition(region.preferredSize == CGSize(width: 654, height: 44))
        precondition(buttons.map { $0.accessibilityIdentifier() } == [
            "tool.rectangle", "tool.circle", "tool.line", "tool.arrow", "tool.pen", "tool.highlighter", "tool.mosaic", "tool.regionHighlight", "tool.text", "tool.number", "undo", "redo",
            "cancel", "output.editor", "output.save", "output.saveAs", "output.copy"
        ])
        precondition(buttons.suffix(4).allSatisfy { !$0.isEnabled })
        region.update(state: ShotToolbarState(selectedTool: .rectangle, canUndo: true, canRedo: true, canOutput: true))
        region.frame.size = region.preferredSize
        region.layoutSubtreeIfNeeded()
        for button in buttons {
            precondition(!button.frame.isEmpty && region.bounds.contains(button.frame))
            precondition(button.isEnabled && button.image?.isTemplate == true)
            precondition(button.image?.size == CGSize(width: 24, height: 24))
            precondition(button.accessibilityLabel()?.isEmpty == false)
            precondition(button.accessibilityRole() == .button && button.identifier?.rawValue == button.accessibilityIdentifier())
            button.performClick(nil)
        }
        precondition(actions == [.tool(.rectangle), .tool(.circle), .tool(.line), .tool(.arrow), .tool(.pen), .tool(.highlighter), .tool(.mosaic), .tool(.regionHighlight), .tool(.text), .tool(.number), .undo, .redo,
                                 .cancel, .output(.editor), .output(.save), .output(.saveAs), .output(.copy)])
        print("SHOT_TOOLBAR_REGION_ACTIONS_PASS")
    }

    static func checkGeometry(_ toolbar: ShotToolbar, in view: SelectionOverlayView, scrolling: Bool) {
        let buttons = toolbar.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
        let centers: [CGFloat] = [26, 62, 98, 134, 170, 206, 242, 278, 314, 350, 399, 435, 484, 520, 556, 592, 628, 664]
        precondition(toolbar.bounds.size == CGSize(width: scrolling ? 690 : 654, height: 44))
        precondition(toolbar.layer?.cornerRadius == 22 && toolbar.layer?.borderWidth == 1)
        precondition(toolbar.layer?.shadowOpacity == 0.3 && toolbar.layer?.shadowRadius == 10)
        precondition(toolbar.layer?.shadowOffset == CGSize(width: 0, height: -5))
        let dividers = toolbar.subviews.filter { !($0 is NSButton) }
        precondition(dividers.map(\.frame) == [CGRect(x: 374, y: 14, width: 1, height: 16),
                                               CGRect(x: 459, y: 14, width: 1, height: 16)])
        let outputs = ["output.save", "output.saveAs", "output.copy"]
        let ids = ["tool.rectangle", "tool.circle", "tool.line", "tool.arrow", "tool.pen", "tool.highlighter", "tool.mosaic", "tool.regionHighlight", "tool.text", "tool.number", "undo", "redo", "cancel", "output.editor"]
        precondition(buttons.map { $0.accessibilityIdentifier() } == ids + (scrolling ? ["scroll"] : []) + outputs)
        for (button, x) in zip(buttons, centers) {
            precondition(button.frame == CGRect(x: x - 18, y: 4, width: 36, height: 36))
            for dx: CGFloat in [-17.5, 0, 17.5] {
                for dy: CGFloat in [-17.5, 0, 17.5] {
                    let point = view.convert(CGPoint(x: x + dx, y: 22 + dy), from: toolbar)
                    precondition(view.hitTest(point) === button)
                }
            }
        }
        for x: CGFloat in [371, 378, 456, 463] {
            precondition(view.hitTest(view.convert(CGPoint(x: x, y: 22), from: toolbar)) === toolbar)
        }
    }

    static func checkIcons(_ toolbar: ShotToolbar) {
        let names = ["Rectangle", "Circle", "Line", "Arrow", "Pen", "Highlighter", "Mosaic", "RegionHighlight", "Text", "Number", "Undo", "Redo", "Close",
                     "OpenInEditor", "ScrollingCapture", "SaveToFolder", "Download", "Copy"]
        let buttons = toolbar.subviews.compactMap { $0 as? NSButton }
        precondition(buttons.count == names.count)
        for (button, name) in zip(buttons, names) {
            let actual = button.image!
            let reference = ShotIcons.load(named: name)!
            precondition(actual.isTemplate && actual.size == CGSize(width: 24, height: 24))
            guard let svgPixels = reference.tiffRepresentation else { preconditionFailure(name) }
            precondition(actual.tiffRepresentation == svgPixels, name)
        }
    }

    static func checkOverlay() throws {
        let screen = CGRect(x: 0, y: 0, width: 800, height: 600)
        let crop = CGRect(x: 120, y: 220, width: 540, height: 210)
        let pixels = CGSize(width: screen.width * scale, height: screen.height * scale)
        let context = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height),
                                bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(gray: 0.75, alpha: 1)
        context.fill(CGRect(origin: .zero, size: pixels))
        let view = SelectionOverlayView(image: context.makeImage()!, displayID: 1,
                                        onPointerDown: { _, _ in }, onPointerMove: { _ in }, onPointerUp: { _, _ in },
                                        onShiftChanged: { _ in }, onZoomIn: {}, onZoomOut: {}, onCopyColor: {},
                                        onOutput: { _ in preconditionFailure() }, onFullScreen: { _ in },
                                        onRestore: { _ in }, onCancel: { preconditionFailure() })
        var scrolls = 0
        view.onScroll = { scrolls += 1 }
        view.frame = screen
        view.pixelScale = scale
        func select(_ rect: CGRect) {
            view.selection = rect
            view.selectedPixels = SelectionSize.pixels(for: rect, in: screen, image: pixels)
        }
        select(crop)
        view.showsRegionToolbar = true
        let toolbar = view.subviews.compactMap { $0 as? ShotToolbar }.first!
        func button(_ id: String) -> NSButton {
            toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == id }!
        }
        func example(_ name: String, scrolling: Bool = true) throws {
            view.layout()
            toolbar.layout()
            let full = view.selection == screen
            precondition(toolbar.frame.maxX == (full ? screen.maxX - 48 : crop.maxX))
            precondition(toolbar.frame.maxY == (full ? screen.maxY : crop.minY - 8))
            precondition(button("scroll").isHidden == !scrolling)
            checkGeometry(toolbar, in: view, scrolling: scrolling)
            try ShotToolbarAlbum.render(toolbar, name, scale: scale)
        }
        checkIcons(toolbar)
        precondition(!button("undo").isEnabled && !button("redo").isEnabled)
        precondition(button("output.save").toolTip == String(localized: "toolbar.save.desktop"))
        precondition(button("output.saveAs").toolTip == String(localized: "toolbar.saveAs"))
        precondition(button("scroll").toolTip == String(localized: "scroll.start", table: "ScrollCapture"))
        try example("selection")
        button("scroll").performClick(nil)
        precondition(scrolls == 1)
        select(screen)
        try example("hidden", scrolling: false)
        select(crop)
        precondition(!button("scroll").isHidden && button("scroll").isEnabled)
        for tool in ["rectangle", "circle", "line", "arrow", "mosaic", "regionHighlight", "text"] {
            button("tool." + tool).performClick(nil)
            precondition(toolbar.state.selectedTool?.rawValue == tool)
            let active = toolbar.subviews.filter { $0.accessibilityValue() as? String == String(localized: "toolbar.selected") }
            precondition(active.count == 1 && active.first === button("tool." + tool))
            try example(tool)
            let panel = view.subviews.compactMap { $0 as? ShapeStyleControls }.first!
            let tip: CGFloat = tool == "mosaic" ? 23 : 25
            guard !panel.isHidden, panel.frame.minX + tip == toolbar.frame.minX + button("tool." + tool).frame.midX else {
                FileHandle.standardError.write(Data("FAIL style panel anchor for \(tool)\n".utf8))
                exit(EXIT_FAILURE)
            }
        }
        let canvas = view.canvas!
        button("tool.rectangle").performClick(nil)
        checkCanvasColors(view: view, canvas: canvas, image: context.makeImage()!)
        button("tool.line").performClick(nil)
        func mouse(_ type: NSEvent.EventType, _ position: CGFloat) -> NSEvent {
            let point = canvas.convert(CGPoint(x: position, y: position), to: nil)
            return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                      windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        canvas.mouseDown(with: mouse(.leftMouseDown, 20))
        canvas.mouseDragged(with: mouse(.leftMouseDragged, 80))
        precondition(canvas.drawing && !button("output.copy").isEnabled && !button("scroll").isEnabled)
        try example("drawing")
        canvas.mouseUp(with: mouse(.leftMouseUp, 80))
        precondition(!canvas.drawing && button("undo").isEnabled && !button("redo").isEnabled)
        try example("committed")
        canvas.mouseDown(with: mouse(.leftMouseDown, 120))
        canvas.mouseUp(with: mouse(.leftMouseUp, 160))
        button("undo").performClick(nil)
        precondition(button("undo").isEnabled && button("redo").isEnabled)
        try example("both")
        button("undo").performClick(nil)
        precondition(!button("undo").isEnabled && button("redo").isEnabled)
        try example("undone")
        button("tool.text").performClick(nil)
        canvas.mouseDown(with: mouse(.leftMouseDown, 40))
        let input = canvas.textInput!
        input.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(input.hasMarkedText() && !button("undo").isEnabled && !button("redo").isEnabled)
        precondition(!button("scroll").isEnabled && button("output.editor").isEnabled)
        try example("composing")
        input.unmarkText()
        precondition(!input.hasMarkedText() && button("undo").isEnabled && !button("redo").isEnabled)
        print("SHOT_TOOLBAR_OVERLAY_PASS")
    }

    static func checkCanvasColors(view: SelectionOverlayView, canvas: EditorCanvas, image: CGImage) {
        let originalDocument = canvas.document
        defer {
            canvas.document = originalDocument
            canvas.onChange?()
        }
        // One detached application-level path through each host. Editable colors
        // are round-tripped through the production model and output raster.
        for isCompact in [true, false] {
            let entryCanvas = isCompact ? canvas : EditorCanvas()
            let editor = ShapeStyleControls(compact: false) { entryCanvas.setStyle($0) }
            let host = NSView(frame: CGRect(x: 0, y: 0, width: 420, height: 240))
            let footer = ShotToolbar(contents: .pinOutputs) { _ in }
            if !isCompact {
                entryCanvas.document = EditorDocument(crop: image)
                entryCanvas.onChange = { [weak editor, weak entryCanvas] in
                    guard let entryCanvas else { return }
                    editor?.update(entryCanvas.currentStyle, tool: entryCanvas.document!.markup.tool)
                }
                for content in [editor, footer] as [NSView] {
                    host.addSubview(content)
                    content.translatesAutoresizingMaskIntoConstraints = false
                }
                NSLayoutConstraint.activate([
                    editor.centerXAnchor.constraint(equalTo: host.centerXAnchor),
                    editor.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
                    footer.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -12),
                    footer.widthAnchor.constraint(equalToConstant: footer.preferredSize.width),
                    footer.heightAnchor.constraint(equalToConstant: footer.preferredSize.height),
                    footer.centerXAnchor.constraint(equalTo: host.centerXAnchor)
                ])
            }
            let panel = isCompact ? view.subviews.compactMap { $0 as? ShapeStyleControls }.first! : editor
            let colors = [0xFF3B30, 0xFF9500, 0xFFCC00, 0x34C759, 0x007AFF, 0xAF52DE, 0x356ABC] + ShapeStyle.palette
            let buttons = panel.subviews.compactMap { $0 as? NSButton }
            func arrange(_ color: Int) {
                if isCompact { view.layout() } else { host.layoutSubtreeIfNeeded() }
                let width: CGFloat = (isCompact ? 160 : 334) + (ShapeStyle.palette.contains(color) ? 0 : 22)
                guard panel.frame.width == width else {
                    FileHandle.standardError.write(Data("FAIL host width \(panel.frame) vs \(width)\n".utf8))
                    exit(EXIT_FAILURE)
                }
                if !isCompact {
                    precondition(host.bounds.contains(panel.frame) && panel.frame.midX == host.bounds.midX)
                    let slider = panel.subviews.compactMap { $0 as? NSSlider }.first!
                    precondition(panel.bounds.contains(slider.frame))
                }
            }
            for (index, color) in colors.enumerated() {
                entryCanvas.document = EditorDocument(crop: image)
                entryCanvas.setStyle(ShapeStyle(rgb: color, width: 4))
                arrange(color)
                entryCanvas.document?.append(CGRect(x: 20, y: 25, width: 60, height: 70))
                if isCompact {
                    precondition(panel.subviews.first { $0.accessibilityIdentifier() == "rectangle.width" }!.accessibilityPerformIncrement())
                } else {
                    let slider = panel.subviews.compactMap { $0 as? NSSlider }.first!
                    slider.doubleValue = log(5)
                    precondition(slider.sendAction(slider.action, to: slider.target))
                }
                precondition(entryCanvas.currentStyle == ShapeStyle(rgb: color, width: 5))
                let next = buttons[index % 8]
                let containing = panel.superview!
                let hit = containing.convert(CGPoint(x: next.bounds.midX, y: next.bounds.midY), from: next)
                precondition(containing.hitTest(hit) === next)
                next.performClick(nil)
                arrange(next.tag)
                entryCanvas.document?.append(CGRect(x: 120, y: 25, width: 60, height: 70))
                precondition(entryCanvas.document?.markup.marks.map(\.style.rgb) == [color, next.tag])
                let data = entryCanvas.document!.outputPNG()!
                entryCanvas.document?.undo()
                precondition(entryCanvas.document?.markup.marks.map(\.style.rgb) == [color])
                entryCanvas.document?.redo()
                precondition(entryCanvas.document!.outputPNG()! == data)
                let source = CGImageSourceCreateWithData(data as CFData, nil)!
                let png = CGImageSourceCreateImageAtIndex(source, 0, nil)!
                let c = CGContext(data: nil, width: png.width, height: png.height, bitsPerComponent: 8,
                                  bytesPerRow: png.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                c.draw(png, in: CGRect(x: 0, y: 0, width: png.width, height: png.height))
                for (x, expected) in [(20, color), (120, next.tag)] {
                    let p = c.data!.advanced(by: 32 * c.bytesPerRow + 4 * x).assumingMemoryBound(to: UInt8.self)
                    precondition(Int(p[0]) << 16 | Int(p[1]) << 8 | Int(p[2]) == expected)
                }
                entryCanvas.select(.text)
                entryCanvas.beginText(PendingText(originalID: nil, origin: .zero, content: "Draft",
                                                   selection: NSRange(location: 0, length: 0), style: ShapeStyle(rgb: color, width: 24)))
                arrange(color)
                var nextStyle = entryCanvas.currentStyle
                nextStyle.width = 25
                entryCanvas.setStyle(nextStyle)
                precondition(entryCanvas.pendingText?.style == ShapeStyle(rgb: color, width: 25))
                precondition(entryCanvas.finishText())
                precondition(entryCanvas.document!.markup.marks.last!.style.rgb == color)
            }
            print("PASS real canvas, 15 colors, draft width, preset clicks, actual hit, next mark, PNG decode, undo and redo. compact=\(isCompact)")
        }
    }
}
