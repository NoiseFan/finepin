import AppKit

/// Exercise the real toolbar, controls and canvas with local events only.
@MainActor
enum RegionHighlightChecks {
    private static func event(_ type: NSEvent.EventType, at point: CGPoint,
                              flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private static func draw(_ canvas: EditorCanvas, from start: CGPoint, to end: CGPoint,
                             cancel: Bool = false, square: Bool = false) throws {
        let viewport = try require(canvas.viewport)
        func point(_ pixel: CGPoint) -> CGPoint {
            let p = CGPoint(x: viewport.frame.minX + pixel.x * viewport.scale,
                            y: viewport.frame.maxY - pixel.y * viewport.scale)
            return canvas.convert(p, to: nil)
        }
        canvas.mouseDown(with: try event(.leftMouseDown, at: point(start)))
        canvas.mouseDragged(with: try event(.leftMouseDragged, at: point(end)))
        if square { canvas.flagsChanged(with: try WindowActionsHost.key(56, .shift)) }
        if cancel { canvas.keyDown(with: try WindowActionsHost.key(53)) }
        canvas.mouseUp(with: try event(.leftMouseUp, at: point(end), flags: square ? .shift : []))
        try check(!canvas.drawing)
    }

    static func run(preferences: CaptureStylePreferences, image: CGImage, album: URL) throws {
        preferences.setColor(4, for: .regionHighlight)
        preferences.setWidth(6, for: .regionHighlight)
        var base = EditorDocument(crop: image, scale: 2)
        base.markup = preferences.snapshot()
        let quick = WindowActionsView(document: base, clipboard: WindowActionsHost.board,
                                      onOutput: { _ in WindowActionsHost.unexpected("unexpected output") },
                                      onCancel: { WindowActionsHost.unexpected("unexpected cancellation") })
        let toolbar = try require(quick.subviews.compactMap { $0 as? ShotToolbar }.first)
        let panel = try require(quick.subviews.compactMap { $0 as? ShapeStyleControls }.first)
        func control(_ id: String, in view: NSView) throws -> NSButton {
            try require(view.subviews.first { $0.accessibilityIdentifier() == id } as? NSButton, id)
        }
        let highlight = try control("tool.regionHighlight", in: toolbar)
        let mosaic = try control("tool.mosaic", in: toolbar)
        highlight.performClick(nil)
        let canvas = quick.canvas
        let blue = ShapeStyle(rgb: ShapeStyle.palette[4], width: 6)
        try check(canvas.selectedTool == .regionHighlight && canvas.currentStyle == blue && !panel.isHidden)
        for width: CGFloat in [360, 438, 510, 960] {
            quick.setFrameSize(CGSize(width: width, height: 740))
            quick.layout()
            toolbar.layout()
            try check(quick.bounds.contains(toolbar.frame) && quick.bounds.contains(panel.frame))
            try checkEqual(highlight.frame.midX - mosaic.frame.midX, 36)
            let center = quick.convert(CGPoint(x: highlight.bounds.midX, y: highlight.bounds.midY), from: highlight)
            let tip = quick.convert(CGPoint(x: 25, y: 0), from: panel)
            try check(quick.hitTest(center) === highlight && abs(center.x - tip.x) < 0.01)
        }
        let swatches = panel.subviews.compactMap { $0 as? NSButton }
        try check(swatches.map(\.tag) == ShapeStyle.palette && Set(swatches.map(\.frame.midY)).count == 2)
        let dial = try require(panel.subviews.first { $0.accessibilityIdentifier() == "regionHighlight.width" })
        let center = dial.convert(CGPoint(x: dial.bounds.midX, y: dial.bounds.midY), to: nil)
        dial.mouseEntered(with: try event(.mouseMoved, at: center))
        try check(panel.visibleHintFrame != nil && dial.accessibilityValue() as? String == "6 px")
        try draw(canvas, from: CGPoint(x: 1380, y: 860), to: CGPoint(x: 220, y: 310))
        let first = try require(canvas.document?.markup.selectedHighlight)
        try checkEqual(first.style, blue)
        let green = try control("regionHighlight.green", in: panel)
        green.performClick(nil)
        let colored = ShapeStyle(rgb: ShapeStyle.palette[3], width: 6)
        try checkEqual(canvas.document?.markup.selectedHighlight?.style, colored)
        dial.mouseDown(with: try event(.leftMouseDown, at: center))
        for (dx, dy, width) in [(4, 0, 7), (-24, 0, 0), (4, -4, 8)] {
            let location = CGPoint(x: center.x + CGFloat(dx), y: center.y + CGFloat(dy))
            dial.mouseDragged(with: try event(.leftMouseDragged, at: location))
            try checkEqual(canvas.currentStyle.width, width)
            try checkEqual(canvas.document?.markup.selectedHighlight?.style, colored)
        }
        dial.mouseUp(with: try event(.leftMouseUp, at: CGPoint(x: center.x + 4, y: center.y - 4)))
        dial.mouseExited(with: try event(.mouseMoved, at: center))
        let temporary = ShapeStyle(rgb: colored.rgb, width: 8)
        try checkEqual(canvas.document?.markup.selectedHighlight?.style, temporary)
        try checkEqual(try canvas.document?.markup.history().undoCount, 3)
        try WindowActionsHost.click("undo", quick)
        try checkEqual(canvas.currentStyle, colored)
        try WindowActionsHost.click("undo", quick)
        try checkEqual(canvas.currentStyle, blue)
        for _ in 0..<2 { try WindowActionsHost.click("redo", quick) }
        let before = try require(canvas.document?.outputPNG())
        let window = NSWindow(contentRect: quick.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = quick
        try WindowFixture.savePreview(quick, in: album, tool: .regionHighlight, name: "highlight.png")
        let source = try quick.editorSource(sessionID: UUID())
        let editor = EditorCanvas(frame: CGRect(x: 0, y: 0, width: 920, height: 568))
        editor.document = try EditorDocument(source: source, accepted: source.handoff(sourceDismissed: true, destinationFocused: true))
        try checkEqual(editor.document?.outputPNG(), before)
        try checkEqual(editor.currentStyle, temporary)
        let bar = ShotToolbar(contents: .editorActions) { action in
            if case .tool(let tool) = action { editor.select(tool) }
        }
        bar.frame.size = bar.preferredSize
        bar.layout()
        try checkEqual(try control("tool.regionHighlight", in: bar).frame.midX - control("tool.mosaic", in: bar).frame.midX, 40)
        let controls = ShapeStyleControls(compact: false) { editor.setStyle($0) }
        controls.tracking = { editor.styleTracking($0) }
        editor.onChange = { [weak controls, weak editor] in
            if let editor { controls?.update(editor.currentStyle, tool: .regionHighlight) }
        }
        controls.update(editor.currentStyle, tool: .regionHighlight)
        let slider = try require(controls.subviews.compactMap { $0 as? NSSlider }.first)
        let row = controls.subviews.compactMap { $0 as? NSButton }
        try check(row.map(\.tag) == ShapeStyle.palette && Set(row.map(\.frame.midY)).count == 1)
        try control("regionHighlight.orange", in: controls).performClick(nil)
        let orange = ShapeStyle(rgb: ShapeStyle.palette[1], width: 8)
        try checkEqual(editor.document?.markup.selectedHighlight?.style, orange)
        controls.tracking?(true)
        for width in [0, 1, 9999, 12] {
            slider.doubleValue = log(Double(width + 1))
            try check(slider.sendAction(slider.action, to: slider.target))
            try checkEqual(editor.currentStyle.width, width)
            try checkEqual(editor.document?.markup.selectedHighlight?.style, orange)
            try checkEqual(slider.accessibilityValueDescription(), "\(width) px")
        }
        controls.tracking?(false)
        try checkEqual(try editor.document?.markup.history().undoCount, 5)
        let adjusted = ShapeStyle(rgb: orange.rgb, width: 12)
        for style in [orange, temporary] {
            editor.document?.undo()
            try checkEqual(editor.document?.markup.selectedHighlight?.style, style)
        }
        for style in [orange, adjusted] {
            editor.document?.redo()
            try checkEqual(editor.document?.markup.selectedHighlight?.style, style)
        }
        let start = CGPoint(x: 1050, y: 670), end = CGPoint(x: 1650, y: 1000)
        try draw(editor, from: start, to: end, cancel: true)
        try checkEqual(editor.document?.markup.marks.count, 1)
        try draw(editor, from: start, to: end, square: true)
        let rect = try require(editor.document?.markup.selectedHighlight?.highlight)
        try check(abs(rect.width - rect.height) < 0.01 && abs(rect.width - 600) < 0.01)
        try checkEqual(editor.document?.markup.marks.map(\.style), [adjusted, adjusted])
        let png = try require(editor.document?.outputPNG())
        try png.write(to: album.appendingPathComponent("highlight-union.png"))
        editor.select(.rectangle)
        editor.select(.regionHighlight)
        editor.setStyle(blue)
        try checkEqual(editor.document?.outputPNG(), png)
        try checkEqual(preferences.width(.regionHighlight), 6)
        try checkEqual(preferences.color(.regionHighlight), 4)
        print("PASS highlight palette, compact dial, slider, two-step undo, editor handoff, Escape and Shift")
    }
}
