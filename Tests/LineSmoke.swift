import AppKit

/// Detached AppKit controls with a synthetic image and private pasteboard.
@main
@MainActor
struct LineSmoke {
    static let board = NSPasteboard.withUniqueName()
    struct Failure: Error { let line: Int }

    static func check(_ condition: Bool, line: Int = #line) throws {
        guard condition else { throw Failure(line: line) }
    }

    static func main() {
        do { try verify() } catch {
            print("FAIL LineSmoke.swift", error)
            exit(1)
        }
    }

    static func verify() throws {
        defer { board.releaseGlobally() }
        let args = CommandLine.arguments
        guard args.count > 2, let factor = Int(args[2]), factor == 1 || factor == 2,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 800 * factor, height: 600 * factor, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure(line: #line) }
        let scale = CGFloat(factor)
        let screen = CGRect(x: 0, y: 0, width: 800, height: 600)
        let crop = CGRect(x: 120, y: 220, width: 540, height: 210)
        context.setFillColor(gray: 0.93, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        guard let image = context.makeImage() else { throw Failure(line: #line) }
        let suite = "dev.finepin.test.line.\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure(line: #line) }
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = CaptureStylePreferences(defaults)
        preferences.setWidth(8, for: .line)
        preferences.setColor(4, for: .line)
        preferences.setColor(3, for: .arrow)
        let overlay = SelectionOverlayView(image: image, displayID: 1, onPointerDown: { _, _ in },
                                          onPointerMove: { _ in }, onPointerUp: { _, _ in }, onShiftChanged: { _ in },
                                          onZoomIn: {}, onZoomOut: {}, onCopyColor: {}, onOutput: { _ in },
                                          onFullScreen: { _ in }, onRestore: { _ in }, onCancel: {})
        overlay.onScroll = {}
        overlay.frame = screen
        overlay.pixelScale = scale
        overlay.initialStyles = preferences.snapshot()
        func select(_ rect: CGRect) {
            overlay.selection = rect
            overlay.selectedPixels = SelectionSize.pixels(for: rect, in: screen, image: CGSize(width: image.width, height: image.height))
        }
        select(crop)
        overlay.showsRegionToolbar = true
        guard let region = overlay.subviews.compactMap({ $0 as? ShotToolbar }).first else { throw Failure(line: #line) }

        func button(_ toolbar: ShotToolbar, _ identifier: String) throws -> NSButton {
            guard let found = toolbar.subviews.compactMap({ $0 as? NSButton }).first(where: {
                $0.accessibilityIdentifier() == identifier
            }) else { throw Failure(line: #line) }
            return found
        }
        func render(_ name: String) throws {
            overlay.layout()
            region.layout()
            try ShotToolbarAlbum.render(region, name, scale: scale)
        }
        func verifyButton(_ toolbar: ShotToolbar) throws {
            let line = try button(toolbar, "tool.line")
            let ellipse = try button(toolbar, "tool.circle")
            let title = args.last == "(zh-Hans)" ? "椭圆" : "Ellipse"
            try check(ellipse.toolTip == title && ellipse.accessibilityLabel() == title)
            try check(ellipse.image?.isTemplate == true && ellipse.image?.tiffRepresentation == ShotIcons.load(named: "Circle")?.tiffRepresentation)
            try check(line.frame.midX - ellipse.frame.midX == (toolbar === region ? 36 : 40))
            let arrow = try button(toolbar, "tool.arrow")
            let chinese = args.last == "(zh-Hans)"
            for (id, icon, title) in [("pen", "Pen", chinese ? "画笔" : "Pen"),
                                      ("highlighter", "Highlighter", chinese ? "荧光笔" : "Highlighter")] {
                let control = try button(toolbar, "tool." + id)
                try check(control.toolTip == title && control.accessibilityLabel() == title)
                try check(control.image?.isTemplate == true && control.image?.tiffRepresentation == ShotIcons.load(named: icon)?.tiffRepresentation)
            }
            let name = chinese ? "直线" : "Line"
            try check(line.toolTip == name && line.accessibilityLabel() == name && line.image?.isTemplate == true)
            try check(arrow.frame.midX - line.frame.midX == (toolbar === region ? 36 : 40))
        }

        try render("selection")
        try verifyButton(region)
        select(screen)
        try render("hidden")
        select(crop)
        for tool in ["rectangle", "circle", "line", "arrow", "pen", "highlighter", "mosaic", "regionHighlight", "text", "number"] {
            try button(region, "tool." + tool).performClick(nil)
            try check(region.state.selectedTool?.rawValue == tool)
            try render(tool)
        }
        try button(region, "tool.line").performClick(nil)
        overlay.layout()
        guard let quick = overlay.canvas else { throw Failure(line: #line) }
        try check(quick.currentStyle == ShapeStyle(rgb: ShapeStyle.palette[4], width: 8))
        func event(_ kind: NSEvent.EventType, in canvas: EditorCanvas, pixel: CGPoint) throws -> NSEvent {
            guard let viewport = canvas.viewport else { throw Failure(line: #line) }
            let point = CGPoint(x: viewport.frame.minX + pixel.x * viewport.scale,
                                y: viewport.frame.maxY - pixel.y * viewport.scale)
            guard let e = NSEvent.mouseEvent(with: kind, location: canvas.convert(point, to: nil), modifierFlags: [],
                                             timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: 1) else { throw Failure(line: #line) }
            return e
        }
        func draw(_ canvas: EditorCanvas, _ from: CGPoint, _ to: CGPoint, preview: Bool = false) throws {
            canvas.mouseDown(with: try event(.leftMouseDown, in: canvas, pixel: from))
            canvas.mouseDragged(with: try event(.leftMouseDragged, in: canvas, pixel: CGPoint(x: 151, y: 84)))
            if preview { try render("drawing") }
            canvas.mouseUp(with: try event(.leftMouseUp, in: canvas, pixel: to))
            try check(!canvas.drawing)
        }
        let folder = URL(fileURLWithPath: args[1])
        func verifyOutput(_ canvas: EditorCanvas) throws -> Data {
            guard let png = canvas.document?.outputPNG() else { throw Failure(line: #line) }
            board.clearContents()
            try check(board.setData(png, forType: .png))
            let file = try ScreenshotFile.saveNewPNG(png, in: folder)
            defer { try? FileManager.default.removeItem(at: file) }
            let saved = try Data(contentsOf: file)
            try check(board.data(forType: .png) == saved)
            canvas.document?.markup.selected = nil
            try check(canvas.document?.outputPNG() == saved)
            return saved
        }
        let start = CGPoint(x: 24, y: 40)
        let end = CGPoint(x: 300, y: 40)
        try draw(quick, start, end, preview: true)
        let first = LineGeometry(start: start, end: end)
        try check(quick.document?.markup.marks.first?.shaft == first)
        try render("committed")
        guard let panel = overlay.subviews.compactMap({ $0 as? ShapeStyleControls }).first,
              let purple = panel.subviews.first(where: { $0.accessibilityIdentifier() == "line.purple" }) as? NSButton,
              let dial = panel.subviews.first(where: { $0.accessibilityIdentifier() == "line.width" })
        else { throw Failure(line: #line) }
        try check(dial.accessibilityValue() as? String == "8 px")
        purple.performClick(nil)
        try check(dial.accessibilityPerformDecrement() && dial.accessibilityPerformDecrement())
        try check(quick.document?.markup.selected == 0 && quick.document?.markup.marks.first?.style.width == 8)
        try button(region, "tool.arrow").performClick(nil)
        try check(quick.currentStyle == ShapeStyle(rgb: ShapeStyle.palette[3], width: 4))
        try button(region, "tool.line").performClick(nil)
        try check(quick.currentStyle == ShapeStyle(rgb: ShapeStyle.palette[5], width: 6))
        try draw(quick, .init(x: 300, y: 155), .init(x: 80, y: 95))
        try button(region, "undo").performClick(nil)
        try render("both")
        guard let doc = quick.document else { throw Failure(line: #line) }
        try check(doc.canRedo && doc.markup.marks.first?.style.width == 8)
        let source = try EditorSource(sessionID: UUID(), image: doc.image, markup: doc.markup, scale: scale)
        let handoff = try source.handoff(sourceDismissed: true, destinationFocused: true)
        let editor = EditorCanvas(frame: CGRect(x: 0, y: 0, width: 580, height: 250))
        editor.document = try EditorDocument(source: source, accepted: handoff)
        let bar = ShotToolbar(contents: .editorActions) { action in
            if case .tool(let tool) = action { editor.select(tool) }
        }
        bar.frame.size = bar.preferredSize
        bar.layout()
        try verifyButton(bar)
        try button(bar, "tool.arrow").performClick(nil)
        try button(bar, "tool.line").performClick(nil)
        try check(editor.selectedTool == .line && editor.currentStyle == quick.currentStyle)
        editor.document?.redo()
        try check(editor.document?.markup.marks.count == 2)
        guard let beforeResize = editor.document?.outputPNG() else { throw Failure(line: #line) }
        editor.setFrameSize(CGSize(width: 490, height: 226))
        editor.layout()
        try check(editor.document?.outputPNG() == beforeResize)
        editor.setFrameSize(CGSize(width: 580, height: 250))
        editor.document?.undo()
        editor.document?.markup.selected = 0
        try draw(editor, end, start)
        try check(editor.document?.canRedo == true && editor.document?.markup.marks.first?.shaft == first)
        let flipped = CGPoint(x: 10, y: 60)
        try draw(editor, end, flipped)
        try check(editor.document?.markup.marks.first?.shaft == LineGeometry(start: start, end: flipped))
        editor.document?.undo()
        try draw(editor, .init(x: 150, y: 40), .init(x: 160, y: 65))
        try check(editor.document?.markup.marks.first?.shaft == first.offset(by: .init(width: 10, height: 25)))
        try draw(editor, .init(x: 80, y: 110), .init(x: 350, y: 140))
        try check(editor.document?.markup.marks.count == 2)
        _ = try verifyOutput(editor)
        try button(region, "undo").performClick(nil)
        try render("undone")
        try button(region, "tool.text").performClick(nil)
        quick.mouseDown(with: try event(.leftMouseDown, in: quick, pixel: .init(x: 60, y: 60)))
        guard let input = quick.textInput else { throw Failure(line: #line) }
        input.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        try check(input.hasMarkedText())
        try render("composing")
        // A fresh editor should restore the saved blue style.
        let fresh = try EditorSource(sessionID: UUID(), image: doc.image, markup: preferences.snapshot(), scale: scale)
        editor.document = try EditorDocument(source: fresh, accepted: fresh.handoff(sourceDismissed: true, destinationFocused: true))
        try button(bar, "tool.line").performClick(nil)
        try check(editor.currentStyle == ShapeStyle(rgb: ShapeStyle.palette[4], width: 8))
        try check(editor.document?.canUndo == false)
        let editorStyles = ShapeStyleControls(compact: false) { editor.setStyle($0) }
        editorStyles.update(editor.currentStyle, tool: .line)
        guard let slider = editorStyles.subviews.compactMap({ $0 as? NSSlider }).first else { throw Failure(line: #line) }
        try check(slider.accessibilityIdentifier() == "line.width" && slider.accessibilityValueDescription() == "8 px")

        // Reuse each surface's own coordinate conversion and mouse handlers.
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * scale, y: y * scale) }
        func exercise(_ canvas: EditorCanvas, _ toolbar: ShotToolbar, savePreview: Bool) throws -> Data {
            let base = canvas.currentStyle
            try draw(canvas, point(38, 42), point(185, 42))
            try draw(canvas, point(38, 76), point(38, 170))
            try draw(canvas, point(87, 170), point(185, 76))
            try button(toolbar, "tool.arrow").performClick(nil)
            try check(canvas.currentStyle == ShapeStyle(rgb: ShapeStyle.palette[3], width: 4))
            try draw(canvas, point(480, 42), point(240, 42))
            canvas.document?.undo()
            try button(toolbar, "tool.line").performClick(nil)
            try check(canvas.currentStyle == base)
            let blank = point(300, 85)
            canvas.mouseDown(with: try event(.leftMouseDown, in: canvas, pixel: blank))
            canvas.mouseUp(with: try event(.leftMouseUp, in: canvas, pixel: blank))
            try draw(canvas, blank, blank)
            try check(canvas.document?.canRedo == true && canvas.document?.markup.marks.count == 3)
            canvas.document?.redo()
            guard case .arrow(let arrow) = canvas.document?.markup.marks.last?.geometry else { throw Failure(line: #line) }
            try check(arrow.start == point(480, 42) && arrow.end == point(240, 42))
            try draw(canvas, point(470, 170), point(594, 170))
            try check(canvas.document?.markup.marks.last?.shaft?.end == point(540, 170))
            canvas.setStyle(ShapeStyle(rgb: ShapeStyle.palette[1], width: 12))
            try draw(canvas, point(360, 170), point(480, 76))
            try draw(canvas, point(278, 170), point(238, 76))
            canvas.document?.undo()
            try draw(canvas, point(238, 76), point(278, 170))
            guard let result = canvas.document else { throw Failure(line: #line) }
            try check(!result.canRedo && result.markup.marks.count == 7 && result.markup.selected == 6)
            try check(result.markup.marks.first?.style == base && result.markup.marks.last?.style.width == 12)
            let saved = try verifyOutput(canvas)
            guard let bitmap = NSBitmapImageRep(data: saved) else { throw Failure(line: #line) }
            try check(bitmap.pixelsWide == 540 * factor && bitmap.pixelsHigh == 210 * factor)
            if savePreview {
                guard let display = CGContext(data: nil, width: bitmap.pixelsWide, height: bitmap.pixelsHigh,
                                              bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                      result.draw(in: display, selectionScale: 1 / scale),
                      let bytes = display.makeImage()?.screenshotPNG(),
                      let selected = ScreenshotFile.rasterOnlyPNG(bytes)
                else { throw Failure(line: #line) }
                try selected.write(to: folder.appendingPathComponent("selected.png"))
                try saved.write(to: folder.appendingPathComponent("output.png"))
            }
            return saved
        }
        let directPNG = try exercise(editor, bar, savePreview: true)
        select(screen)
        select(crop)
        overlay.initialStyles = preferences.snapshot()
        try button(region, "tool.line").performClick(nil)
        overlay.layout()
        guard let second = overlay.canvas else { throw Failure(line: #line) }
        try check(second.currentStyle == ShapeStyle(rgb: ShapeStyle.palette[4], width: 8))
        let quickPNG = try exercise(second, region, savePreview: false)
        try check(quickPNG == directPNG)

        // Reflow the same toolbar at widths that used to fit before adding Line.
        for width: CGFloat in [420, 438, 474, 500, 548, 620, 800] {
            overlay.setFrameSize(CGSize(width: width, height: 600))
            overlay.layout()
            region.layout()
            try check(overlay.bounds.contains(region.frame) && !panel.isHidden)
            print("Region toolbar", width, region.frame, region.bounds)
            try check(abs(region.bounds.width - 690) < 0.01 && abs(region.bounds.height - 44) < 0.01)
            let ratio = min(1, width / 690)
            try check(abs(region.frame.width - min(width, 690)) < 0.01)
            for (key, x) in [("tool.rectangle", 26), ("tool.circle", 62), ("tool.line", 98), ("tool.pen", 170), ("tool.highlighter", 206),
                             ("tool.regionHighlight", 278), ("tool.number", 350), ("output.saveAs", 628), ("output.copy", 664)] {
                let b = try button(region, key)
                let center = overlay.convert(CGPoint(x: b.bounds.midX, y: b.bounds.midY), from: b)
                try check(abs(center.x - region.frame.minX - CGFloat(x) * ratio) < 0.01)
                let rect = overlay.convert(b.bounds, from: b)
                for x in [rect.minX + 1, rect.midX, rect.maxX - 1] {
                    try check(overlay.hitTest(CGPoint(x: x, y: center.y)) === b)
                }
                if key == "tool.line" { try check(abs(panel.frame.minX + 25 - center.x) < 0.01) }
            }
        }
        let fixed = WindowActionsView(document: doc, clipboard: board, onOutput: { _ in }, onCancel: {})
        guard let fixedBar = fixed.subviews.compactMap({ $0 as? ShotToolbar }).first,
              let fixedPanel = fixed.subviews.compactMap({ $0 as? ShapeStyleControls }).first
        else { throw Failure(line: #line) }
        let line = try button(fixedBar, "tool.line")
        line.performClick(nil)
        try check(fixed.canvas.selectedTool == .line)
        for width: CGFloat in [360, 420, 438, 474, 500, 548, 620, 800] {
            fixed.setFrameSize(CGSize(width: width, height: 440))
            fixed.layout()
            fixedBar.layout()
            try check(fixed.bounds.contains(fixedBar.frame) && fixed.bounds.contains(fixedPanel.frame))
            for id in ["tool.rectangle", "tool.pen", "tool.highlighter", "tool.number", "output.saveAs", "output.copy"] {
                let control = try button(fixedBar, id)
                let rect = fixed.convert(control.bounds, from: control)
                try check(fixed.bounds.contains(rect) && !control.isHidden)
                for x in [rect.minX + 1, rect.midX, rect.maxX - 1] {
                    try check(fixed.hitTest(CGPoint(x: x, y: rect.midY)) === control)
                }
            }
            let center = fixed.convert(CGPoint(x: line.bounds.midX, y: line.bounds.midY), from: line)
            let tip = fixed.convert(CGPoint(x: 25, y: 0), from: fixedPanel)
            try check(abs(center.x - tip.x) < 0.01 && fixed.hitTest(center) === line)
        }
        try checkEdges(second, image: image, scale: scale, event: event)
        try checkEdges(editor, image: image, scale: scale, event: event)
        try checkAngles(quick: second, editor: editor, scale: scale, folder: folder, output: verifyOutput)
        try check(preferences.width(.line) == 8 && preferences.color(.line) == 4)
        print("PASS line controls, two canvases, gestures, history, clean PNG", scale, args.last ?? "")
    }
}
