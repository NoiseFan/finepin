import AppKit
import ImageIO

final class SelectionOverlayView: NSView {
    func drawSelectionHandles(in rect: CGRect) { preconditionFailure("Unexpected overlay") }
}

@main
@MainActor
struct TextEditingShowcase {
    static let board = NSPasteboard.withUniqueName()
    static let album = URL(fileURLWithPath: CommandLine.arguments[1])
    static let scratch = URL(fileURLWithPath: CommandLine.arguments[2])
    static let bounds = CGRect(x: 0, y: 0, width: 360, height: 180)
    static let start = CGPoint(x: 80, y: 50)
    static let red = ShapeStyle(rgb: 0xFF3B30, width: 20)
    static let blue = ShapeStyle(rgb: 0x007AFF, width: 26)

    struct Failure: Error { let message: String }

    static func check(_ value: Bool, _ reason: String = "", line: UInt = #line) throws {
        if !value { throw Failure(message: "TextEditingShowcase line \(line) \(reason)") }
    }

    static func bitmap(_ factor: Int = 1) -> CGContext {
        let c = CGContext(data: nil, width: 360 * factor, height: 180 * factor, bitsPerComponent: 8,
                          bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: CGFloat(factor), y: CGFloat(factor))
        c.setFillColor(gray: 0.2, alpha: 1)
        c.fill(bounds)
        return c
    }

    static func canvas(embedded: Bool, density: Int = 1) -> EditorCanvas {
        let canvas = EditorCanvas(frame: bounds)
        canvas.embedded = embedded
        if !embedded { canvas.setFrameSize(CGSize(width: 400, height: 220)) }
        canvas.document = EditorDocument(crop: bitmap(density).makeImage()!, scale: CGFloat(density))
        canvas.select(.text)
        canvas.setStyle(red)
        return canvas
    }

    static func click(_ canvas: EditorCanvas, _ pixel: CGPoint, count: Int = 1) {
        let viewport = canvas.viewport!
        let point = CGPoint(x: viewport.frame.minX + pixel.x * viewport.scale,
                            y: viewport.frame.maxY - pixel.y * viewport.scale)
        func mouse(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                              windowNumber: 0, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
        }
        canvas.mouseDown(with: mouse(.leftMouseDown))
        canvas.mouseUp(with: mouse(.leftMouseUp))
    }

    static func escape(_ input: AnnotationTextView) {
        input.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: 0, context: nil, characters: "\u{1b}",
                                             charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
    }

    @discardableResult
    static func snapshot(_ canvas: EditorCanvas, _ name: String? = nil, caret: Bool = false) throws -> CGImage {
        try check(canvas.window == nil)
        let target = bitmap(2)
        let viewport = canvas.viewport!.frame
        target.translateBy(x: -viewport.minX, y: -viewport.minY)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: target, flipped: false)
        canvas.draw(canvas.bounds)
        if let input = canvas.textInput {
            target.clip(to: input.frame)
            target.translateBy(x: input.frame.minX - input.bounds.minX, y: input.frame.maxY + input.bounds.minY)
            target.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: target, flipped: true)
            input.draw(input.bounds)
            // No first responder exists offscreen. Request the visible blink
            // phase explicitly at the end of this fixture's last line.
            if caret {
                let manager = input.layoutManager!
                let line = manager.lineFragmentUsedRect(forGlyphAt: manager.numberOfGlyphs - 1, effectiveRange: nil)
                let rect = CGRect(x: input.textContainerOrigin.x + line.maxX,
                                  y: input.textContainerOrigin.y + line.minY, width: 2, height: line.height)
                input.drawInsertionPoint(in: rect, color: input.insertionPointColor, turnedOn: true)
            }
        }
        let image = target.makeImage()!
        if let name {
            let png = ScreenshotFile.rasterOnlyPNG(image.screenshotPNG()!)!
            try png.write(to: album.appendingPathComponent(name + ".png"))
        }
        return image
    }

    static func origin(_ view: EditorCanvas, _ input: AnnotationTextView) throws {
        let port = view.viewport!
        let anchor = CGPoint(x: port.frame.minX + input.anchor.x * port.scale,
                             y: port.frame.maxY - input.anchor.y * port.scale)
        let measured = input.convert(input.textContainerOrigin, to: view)
        try check(abs(measured.x - anchor.x) < 0.001 && abs(measured.y - anchor.y) < 0.001,
                  "actual \(measured), expected \(anchor), input \(input.frame) bounds \(input.bounds) origin \(input.textContainerOrigin)")
        try check(input.frame == input.guideFrame.intersection(port.frame))
        try check(abs(input.guideFrame.minX - anchor.x + 11) < 0.001)
        try check(abs(input.guideFrame.maxY - anchor.y - 6) < 0.001)
        try check(input.textContainer!.widthTracksTextView == false)
    }

    static func bytes(_ image: CGImage) -> Data { image.dataProvider!.data! as Data }

    static func states(_ view: EditorCanvas, label: String) throws {
        click(view, start)
        let input = view.textInput!
        input.insertText("Active Text", replacementRange: input.selectedRange())
        try origin(view, input)
        try check(input.frame.size == CGSize(width: 118, height: 36))
        try snapshot(view, label + "-single", caret: true)
        input.insertNewline(nil)
        try check(input.frame.size == CGSize(width: 118, height: 60))
        input.insertText("Line two", replacementRange: input.selectedRange())
        try origin(view, input)
        try check(input.frame.size == CGSize(width: 118, height: 60))
        let pad = CGPoint(x: input.frame.minX + 1, y: input.frame.midY)
        try check(view.hitTest(pad) === input)
        try check(view.hitTest(CGPoint(x: pad.x - 2, y: pad.y)) !== input)
        let editing = try snapshot(view)
        let visible = try snapshot(view, label + "-multi", caret: true)
        let caret = bytes(visible)
        escape(input)
        try check(view.textInput == nil && view.document!.markup.selected == 0)
        let selected = try snapshot(view, label + "-selected")
        let text = view.document!.markup.marks[0].text!
        try check(text.origin == start && text.content == "Active Text\nLine two")
        view.select(.arrow)
        try check(view.document!.markup.selected == nil)
        let plain = try snapshot(view, label + "-default")
        // Compare the guide region independently from native glyph rasterization.
        let edit = bytes(editing), focus = bytes(selected), none = bytes(plain)
        var changed = 0
        let nativeHeight = Int(input.layoutManager!.defaultLineHeight(for: input.font!) * 2)
        var caretRows = 0
        for y in 0..<360 {
            var caretRed = 0
            for x in 0..<720 {
                let i = y * selected.bytesPerRow + x * 4
                if caret[i] != edit[i] {
                    try check((304..<313).contains(x) && (100 + nativeHeight..<100 + 2 * nativeHeight).contains(y))
                    caretRed += Int(caret[i]) - Int(edit[i])
                }
                let outer = (138..<374).contains(x) && (88..<208).contains(y)
                // Include the antialiased inner arc of the 3 pt corners.
                let inner = (144..<368).contains(x) && (94..<202).contains(y)
                if outer && !inner {
                    try check(edit[i] == focus[i])
                    if focus[i] != none[i] { changed += 1 }
                } else {
                    try check(focus[i] == none[i], "Unexpected second guide or shifted committed text")
                }
            }
            // A 1 pt caret on a 2x backing may span three pixels after antialiasing.
            if caretRed != 0 {
                try check(abs(caretRed - 2 * (255 - 51)) <= 4)
                caretRows += 1
            }
        }
        try check(caretRows == nativeHeight && changed > 400)
        // On the 2x raster each six-pixel period covers two pixels of
        // half-opacity red, regardless of the rounded corner's dash phase.
        let samples = (180..<216).map { Int(focus[89 * selected.bytesPerRow + $0 * 4]) }
        try check(samples.prefix(30).elementsEqual(samples.dropFirst(6)))
        try check(abs(samples.reduce(0, +) - 36 * 51 - 12 * 102) <= 12)
        try check(samples.max()! <= 154 && samples.min()! == 51)
        try check(view.hitTest(pad) !== input)
        // Double-click near the left edge of the second line after the tool switch.
        click(view, CGPoint(x: 81, y: 84), count: 2)
        let reopened = view.textInput!
        try check(reopened.originalID == text.id && reopened.selectedRange() == NSRange(location: 12, length: 0))
        let reedit = try snapshot(view)
        try check(bytes(reedit) == edit, "Reopening must not double-paint the body or border")
        reopened.insertText("X", replacementRange: reopened.selectedRange())
        escape(reopened)
        try check(view.document!.markup.marks[0].text?.content == "Active Text\nXLine two")
        view.document!.undo()
        try check(view.document!.markup.marks[0].text == text)
        view.document!.redo()
        try check(view.document!.markup.marks[0].text?.id == text.id)
        print("PASS", label, "118x36/60 single, multiline, guide, selection, default, second-line reedit and history")
    }

    static func clipping(_ embedded: Bool) throws {
        let view = canvas(embedded: embedded, density: 2)
        let viewport = view.viewport!
        let at = CGPoint(x: 710, y: 20)
        click(view, at)
        let field = view.textInput!
        field.insertText("Line one is long", replacementRange: field.selectedRange())
        field.insertNewline(nil)
        field.insertText("Line two", replacementRange: field.selectedRange())
        try origin(view, field)
        try check(field.frame.maxX == viewport.frame.maxX && field.frame.width == 16)
        try check(field.guideFrame.width > 120 && field.guideFrame.height == 60)
        let manager = field.layoutManager!
        manager.ensureLayout(for: field.textContainer!)
        var rows = 0
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) {
            _, _, _, _, _ in rows += 1
        }
        try check(rows == 2)
        let outside = CGPoint(x: viewport.frame.maxX + 1, y: field.frame.midY)
        try check(view.hitTest(outside) !== field)
        escape(field)
        let original = view.document!.markup.marks[0].text!
        try check(original.origin == at && original.content == "Line one is long\nLine two")
        click(view, CGPoint(x: 712, y: 84), count: 2)
        try check(view.textInput!.selectedRange() == NSRange(location: 17, length: 0))
        let narrow = view.textInput!
        try origin(view, narrow)
        let automatic = NSRange(location: NSNotFound, length: 0)
        narrow.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0), replacementRange: automatic)
        try check(narrow.hasMarkedText() && narrow.frame.width == 16 && !view.finishText())
        try origin(view, narrow)
        narrow.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: automatic)
        try check(narrow.string == original.content && narrow.selectedRange().location == 17)
        escape(narrow)
        click(view, CGPoint(x: 4, y: 4))
        let edge = view.textInput!
        edge.insertText("Trimmed", replacementRange: edge.selectedRange())
        try origin(view, edge)
        try check(edge.frame.minX == viewport.frame.minX && edge.frame.maxY == viewport.frame.maxY)
        try check(edge.textContainerOrigin == CGPoint(x: 2, y: 2))
        escape(edge)
        try check(view.document!.recrop(to: CGRect(x: 12, y: 12, width: 680, height: 320)))
        let old = view.document!.markup.marks[1].text!
        try check(old.origin == CGPoint(x: -8, y: -8))
        click(view, CGPoint(x: 2, y: 4), count: 2)
        try origin(view, view.textInput!)
        try check(view.textInput!.originalID == old.id)
        print("PASS 2x five remaining points, no wrap, padding hit clip and left/top recrop")
    }

    static func closeDuringTextCommit(_ embedded: Bool) throws {
        let view = canvas(embedded: embedded)
        click(view, start)
        guard let input = view.textInput else { throw Failure(message: "Missing text input") }
        input.insertText("Draft", replacementRange: input.selectedRange())
        var committed: String?
        view.onChange = { [weak view] in
            committed = view?.document?.markup.marks.first?.text?.content
            view?.document = nil
        }
        click(view, CGPoint(x: 220, y: 110))
        try check(committed == "Draft" && view.document == nil && view.textInput == nil && !view.drawing)
        print("PASS closing the document on text commit stops the pending click")
    }

    static func compositionAndHandoff() throws {
        let quick = canvas(embedded: true, density: 2)
        click(quick, start)
        let field = quick.textInput!
        field.insertText("A🙂B", replacementRange: field.selectedRange())
        let range = NSRange(location: 1, length: 2)
        field.setSelectedRange(range)
        let automatic = NSRange(location: NSNotFound, length: 0)
        let width = field.frame.width
        field.setMarkedText("pinyinzuzi", selectedRange: NSRange(location: 10, length: 0), replacementRange: automatic)
        try check(field.hasMarkedText() && field.frame.width > width && !quick.finishText())
        try origin(quick, field)
        let draft = quick.pendingText!
        try check(draft.content == "A🙂B" && draft.selection == range && draft.origin == start)
        let source = try EditorSource(sessionID: UUID(), image: quick.document!.image,
                                      markup: quick.document!.markup, scale: 2, draft: draft)
        let handoff = try source.handoff(sourceDismissed: true, destinationFocused: true)
        let editor = canvas(embedded: false, density: 2)
        editor.document = try EditorDocument(source: source, accepted: handoff)
        editor.beginText(source.draft!)
        let live = editor.textInput!
        try check(!live.hasMarkedText() && live.selectedRange() == range && live.string == "A🙂B")
        editor.setFrameSize(CGSize(width: 580, height: 310))
        editor.layoutText()
        try origin(editor, live)
        try check(live.selectedRange() == range && live.frame.width > width)
        editor.setStyle(blue)
        try check(live.selectedRange() == range && live.font!.pointSize == 39)
        live.insertText("拼", replacementRange: live.selectedRange())
        escape(live)
        try check(editor.document!.markup.marks[0].text?.content == "A拼B")
        field.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: automatic)
        try check(!field.hasMarkedText() && field.string == draft.content && field.selectedRange() == range)
        field.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0), replacementRange: automatic)
        field.insertText("拼", replacementRange: automatic)
        try check(!field.hasMarkedText() && field.string == "A拼B")
        print("PASS controlled marked text, UTF-16 replacement, handoff, zoom, style and composition cancellation")
    }

    static func outputs(_ embedded: Bool, density: Int) throws {
        let view = canvas(embedded: embedded, density: density)
        view.setStyle(blue)
        click(view, start)
        let input = view.textInput!
        input.insertText("AXB\nHello", replacementRange: input.selectedRange())
        try check(view.finishText() && view.document!.markup.selected == 0)
        let doc = view.document!
        let png = doc.outputPNG()!
        board.clearContents()
        try check(board.setData(png, forType: .png))
        let saved = try ScreenshotFile.saveNewPNG(doc.outputPNG()!, in: scratch)
        let chosen = scratch.appendingPathComponent(UUID().uuidString + ".png")
        try doc.outputPNG()!.write(to: chosen, options: .atomic)

        // Independent original-size reference, with no editor layout or guides.
        let reference = bitmap(density)
        NSGraphicsContext.saveGraphicsState()
        reference.translateBy(x: 0, y: bounds.height)
        // Rasterize at the source pixel size, including optical font sizing.
        reference.scaleBy(x: 1 / CGFloat(density), y: -1 / CGFloat(density))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: reference, flipped: true)
        let font = NSFont.systemFont(ofSize: 26 * CGFloat(density))
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(cgColor: blue.color)!]
        let advance = NSLayoutManager().defaultLineHeight(for: font)
        ("AXB" as NSString).draw(at: start, withAttributes: attributes)
        ("Hello" as NSString).draw(at: CGPoint(x: start.x, y: start.y + advance), withAttributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
        let expected = bytes(reference.makeImage()!)
        for payload in [board.data(forType: .png)!, try Data(contentsOf: saved), try Data(contentsOf: chosen)] {
            let source = CGImageSourceCreateWithData(payload as CFData, nil)!
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
            try check(image.width == 360 * density && image.height == 180 * density)
            let actual = bitmap(density)
            actual.draw(image, in: bounds)
            let result = bytes(actual.makeImage()!)
            let errors = zip(expected, result).filter { abs(Int($0) - Int($1)) > 2 }.count
            try check(errors == 0, "Unexpected original-size channel differences \(errors) at \(density)x")
        }
        print("PASS", density, "native scale, private board, save, atomic save as")
    }

    static func main() throws {
        defer { board.releaseGlobally() }
        for embedded in [true, false] {
            try states(canvas(embedded: embedded), label: embedded ? "quick" : "editor")
            try clipping(embedded)
            try closeDuringTextCommit(embedded)
            try outputs(embedded, density: 1)
            try outputs(embedded, density: 2)
        }
        try compositionAndHandoff()
    }
}
