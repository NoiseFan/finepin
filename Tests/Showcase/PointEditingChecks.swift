import AppKit
import ImageIO

extension ScrollRegionSmoke {
    static func checkPointEditing(_ directory: URL) async throws {
        func submit(_ field: NSTextField, _ text: String, in control: SelectionSizeControl) {
            field.stringValue = text
            control.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        }
        func fields(_ h: Harness) -> [NSTextField] {
            h.size.subviews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
        }
        func set(_ view: SelectionOverlayView, _ rect: CGRect) {
            let image = CGSize(width: view.image.width, height: view.image.height)
            let pixels = SelectionSize.pixels(for: rect, in: view.bounds, image: image)!
            if let canvas = view.canvas { precondition(canvas.document!.recrop(to: pixels)) }
            view.selection = rect
            view.selectedPixels = pixels
        }
        let native = CGSize(width: 1600, height: 1000)
        let scaled = Harness(directory, snapshot: page(width: 1600, height: 1000))
        scaled.view.frame = CGRect(x: 0, y: 0, width: 973, height: 611)
        let stored = CGRect(x: 0, y: 0, width: 493, height: 345)
        let restored = SelectionSize.points(for: stored, in: scaled.view.bounds, image: native)
        set(scaled.view, restored)
        let width = fields(scaled)[0]
        var changes = 0
        scaled.view.onAdjustSelection = { [unowned scaled] next, update in
            precondition(update == .committed)
            changes += 1
            set(scaled.view, next)
        }
        let original = width.stringValue
        precondition(SelectionSize.pointValue(original) == 299.81 && scaled.size.frame.width > 128)
        for input in [original, "299.810", "0.001", "0.0000000001", "0." + String(repeating: "0", count: 4096) + "1"] {
            submit(width, input, in: scaled.size)
            precondition(width.stringValue == original && changes == 0 && scaled.view.selectedPixels == stored)
        }
        let fieldEditor = NSTextView(frame: .zero)
        for command in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)),
                        #selector(NSResponder.insertBacktab(_:)), #selector(NSResponder.cancelOperation(_:))] {
            fieldEditor.string = command == #selector(NSResponder.cancelOperation(_:)) ? "310" : original
            precondition(scaled.size.control(width, textView: fieldEditor, doCommandBy: command))
            precondition(fieldEditor.string == original)
            submit(width, fieldEditor.string, in: scaled.size)
            precondition(changes == 0 && scaled.view.selection == restored && scaled.view.selectedPixels == stored)
        }
        set(scaled.view, CGRect(x: 0, y: 0, width: 200, height: 180))
        submit(width, "300", in: scaled.size)
        precondition(scaled.view.selectedPixels == CGRect(x: 0, y: 705, width: 494, height: 295))
        scaled.size.toggleLock()
        submit(width, "400", in: scaled.size)
        precondition(scaled.view.selection == CGRect(x: 0, y: 0, width: 400, height: 240))
        print("PASS 493px restore and no-change field delegates, 494x295 native crop, 400x240 locked points")

        var outputs = [ShotToolbarOutput]()
        let h = Harness(directory) { outputs.append($0) }
        let view = h.view
        var stages: [SelectionOverlayView.SelectionUpdate] = []
        view.onAdjustSelection = { [unowned view] rect, update in
            stages.append(update)
            set(view, rect)
        }
        h.select(CGRect(x: 100, y: 100, width: 300, height: 180))
        let w = fields(h)[0]
        for value in [300.1, 300.4] {
            submit(w, String(value), in: h.size)
            precondition(view.selection?.width == 300 && view.selectedPixels?.width == 600 && w.stringValue == "300")
        }
        let odd = CGRect(x: 201, y: 61, width: 815, height: 345)
        set(view, SelectionSize.points(for: odd, in: screen, image: signature.pixels))
        precondition(fields(h).compactMap { SelectionSize.pointValue($0.stringValue) } == [407.5, 172.5])
        h.layout()
        precondition(screen.contains(h.size.frame) && !h.size.frame.intersects(h.primary.frame))
        h.select(CGRect(x: 200, y: 150, width: 300, height: 180))
        func click(_ key: String) {
            let button = h.primary.subviews.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == key }!
            button.performClick(nil)
        }
        click("tool.rectangle")
        h.layout()
        let canvas = view.canvas!
        canvas.document!.append(CGRect(x: 60, y: 80, width: 80, height: 70))
        canvas.document!.append(CGRect(x: 90, y: 95, width: 30, height: 20))
        canvas.document!.undo()
        let history = try canvas.document!.markup.history()
        func checkHistory() throws {
            let current = try canvas.document!.markup.history()
            precondition(current.revision == history.revision && current.undoCount == history.undoCount)
            precondition(current.redoCount == history.redoCount && canvas.document!.canRedo)
            // JSON object order is unspecified. Compare the full decoded
            // payload, including style, selected index and both branches.
            let expected = try JSONSerialization.jsonObject(with: history.encodedAnnotations) as! NSDictionary
            let actual = try JSONSerialization.jsonObject(with: current.encodedAnnotations) as! NSDictionary
            precondition(actual == expected)
            if current != history { print("PASS equivalent history with reordered JSON keys") }
        }
        let before = ScreenshotFile.rasterOnlyPNG(canvas.document!.outputPNG()!)!
        h.size.toggleLock()
        func mouse(_ kind: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: kind, location: CGPoint(x: x, y: 240), modifierFlags: [], timestamp: 0,
                               windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: mouse(.leftMouseDown, 500))
        view.mouseDragged(with: mouse(.leftMouseDragged, 600))
        precondition(view.selection == CGRect(x: 200, y: 120, width: 400, height: 240))
        view.keyDown(with: key(53))
        try checkHistory()
        precondition(view.selection?.size == CGSize(width: 300, height: 180))
        precondition(stages == [.adjustmentPreview, .adjustmentPreview])
        h.entry!.performClick(nil)
        try await awaitCondition("first frame overlay") { h.starts == 1 }
        precondition(h.size.isDisabled && canvas.isHidden && fields(h).isEmpty)
        precondition(h.size.state.frozenPoints == CGSize(width: 300, height: 180))
        precondition(h.size.accessibilityRole() == .staticText && h.size.accessibilityLabel() == "300 × 180 pt")
        h.feed!.finish()
        try await awaitCondition("first frame restore") { h.events.count == 1 }
        guard case .restore = h.events[0] else { preconditionFailure("Expected a first-frame failure") }
        try checkHistory()
        precondition(view.canvas === canvas && !canvas.isHidden)
        precondition(h.size.state.lockedSize == CGSize(width: 300, height: 180) && !h.size.isDisabled)
        precondition(before == ScreenshotFile.rasterOnlyPNG(canvas.document!.outputPNG()!))
        for action in ["output.copy", "output.save", "output.saveAs", "output.editor"] { click(action) }
        precondition(outputs == [.copy, .save, .saveAs, .editor])
        let pin = PinSource(displayID: 42, displaySize: screen.size, imageSize: signature.pixels,
                            selection: view.selectedPixels!, signature: signature)!
        precondition(pin.sourceRect.size == CGSize(width: 300, height: 180) && pin.selection.width == 600)
        let source = CGImageSourceCreateWithData(before as CFData, nil)!
        let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        precondition(decoded.width == 600 && decoded.height == 360)
        print("PASS rounded 600px edit, odd crop, drag Escape, failed freeze, ratio, history, output routes and native PNG")

        view.mouseDown(with: mouse(.leftMouseDown, 500))
        view.mouseDragged(with: mouse(.leftMouseDragged, 550))
        view.mouseUp(with: mouse(.leftMouseUp, 600))
        precondition(stages.suffix(2) == [.adjustmentPreview, .committed])
        precondition(view.selection == CGRect(x: 200, y: 120, width: 400, height: 240))
        print("PASS two rounded edits kept the same crop, drag and Escape preview only, mouse-up committed")

        let small = Harness(directory)
        small.select(CGRect(x: 10, y: 10, width: 15, height: 16))
        small.entry!.performClick(nil)
        precondition(small.view.selectedPixels?.width == 30 && small.checks == ["access"] && small.session == nil)
        small.select(CGRect(x: 10, y: 10, width: 16, height: 16))
        small.entry!.performClick(nil)
        try await awaitCondition("exact minimum") { small.starts == 1 }
        precondition(small.view.selectedPixels?.size == CGSize(width: 32, height: 32))
        small.run?.cancel()
        print("PASS native scroll threshold: 15pt blocked, 16pt at 2x starts")
    }
}
