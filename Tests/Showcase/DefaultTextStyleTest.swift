import AppKit

extension NumberInputTest {
    static func verifyTextStyles(_ preferences: CaptureStylePreferences) throws {
        let saved = ShapeStyle(rgb: ShapeStyle.palette[5], width: 30)
        let temporary = ShapeStyle(rgb: ShapeStyle.palette[3], width: 36)
        let frame = CGRect(x: 0, y: 0, width: 640, height: 360)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure(line: #line) }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(frame)
        guard let image = context.makeImage() else { throw Failure(line: #line) }
        let overlay = SelectionOverlayView(image: image, displayID: 1,
                                           onPointerDown: { _, _ in }, onPointerMove: { _ in }, onPointerUp: { _, _ in },
                                           onShiftChanged: { _ in }, onZoomIn: {}, onZoomOut: {}, onCopyColor: {},
                                           onOutput: { _ in }, onFullScreen: { _ in }, onRestore: { _ in }, onCancel: {})
        overlay.frame = frame
        overlay.initialStyles = preferences.snapshot()
        overlay.selection = frame
        overlay.selectedPixels = frame
        overlay.showsRegionToolbar = true
        guard let toolbar = overlay.subviews.compactMap({ $0 as? ShotToolbar }).first,
              let text = toolbar.subviews.compactMap({ $0 as? NSButton }).first(where: {
                  $0.accessibilityIdentifier() == "tool.text"
              }) else { throw Failure(line: #line) }
        text.performClick(nil)
        overlay.layout()
        guard let canvas = overlay.canvas else { throw Failure(line: #line) }
        try check(canvas.embedded && canvas.selectedTool == .text && canvas.currentStyle == saved)
        canvas.beginText(PendingText(originalID: nil, origin: CGPoint(x: 20, y: 24), content: "First",
                                     selection: NSRange(location: 2, length: 0), style: canvas.currentStyle))
        try check(canvas.finishText())
        try check(canvas.document?.markup.marks.first?.style == saved)
        canvas.document?.markup.selected = nil
        canvas.beginText(PendingText(originalID: nil, origin: CGPoint(x: 20, y: 150), content: "AB",
                                     selection: NSRange(location: 1, length: 0), style: canvas.currentStyle))
        canvas.setStyle(temporary)
        guard let document = canvas.document, let draft = canvas.pendingText else { throw Failure(line: #line) }
        try check(draft.style == temporary && draft.selection == NSRange(location: 1, length: 0))
        let source = try EditorSource(sessionID: UUID(), image: image, markup: document.markup, draft: draft)
        let handoff = try source.handoff(sourceDismissed: true, destinationFocused: true)
        let editor = EditorCanvas(frame: frame)
        editor.document = try EditorDocument(source: source, accepted: handoff)
        editor.beginText(draft)
        editor.textInput?.insertText("X", replacementRange: draft.selection)
        try check(editor.finishText())
        try check(editor.document?.markup.marks.map(\.style) == [saved, temporary])
        try check(editor.document?.markup.marks.last?.text?.content == "AXB")
        editor.document?.undo()
        try check(editor.document?.markup.marks.map(\.style) == [saved])
        editor.document?.redo()
        try check(editor.document?.markup.marks.map(\.style) == [saved, temporary])
        editor.select(.arrow)
        editor.select(.text)
        try check(editor.currentStyle == temporary)
        guard let png = editor.document?.outputPNG(), let pixels = NSBitmapImageRep(data: png) else {
            throw Failure(line: #line)
        }
        try check(pixels.pixelsWide == 640 && pixels.pixelsHigh == 360 && pixels.bitsPerSample == 8)
        try check(pixels.samplesPerPixel == 4)
        var sample = [Int](repeating: 0, count: 4)
        for (start, style) in [(24, saved), (150, temporary)] {
            let expected = [style.rgb >> 16, style.rgb >> 8 & 255, style.rgb & 255, 255]
            var matches = 0
            for y in start..<(start + 55) {
                for x in 20..<180 {
                    pixels.getPixel(&sample, atX: x, y: y)
                    if sample == expected { matches += 1 }
                }
            }
            try check(matches > 20)
        }
        let next = try EditorSource(sessionID: UUID(), image: image, markup: preferences.snapshot())
        editor.document = try EditorDocument(source: next, accepted: next.handoff(sourceDismissed: true, destinationFocused: true))
        editor.select(.text)
        try check(editor.currentStyle == saved && editor.document?.markup.marks.isEmpty == true)
        print("PASS saved and session text styles, draft handoff, undo/redo, PNG pixels and new editor")
    }
}
