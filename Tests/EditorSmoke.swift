import AppKit

extension RegionToolbarSmoke {
    static func exerciseEditor(_ controller: RegionCaptureController, board: NSPasteboard, folder: URL,
                               badFolder: RegionCaptureController, interactive: Bool) throws {
        if interactive {
            let selection = try selectedOverlay(controller)
            fputs("Click Open in Editor, draw a rectangle, undo, redo, then press Escape.\n", stderr)
            try wait("interactive handoff", timeout: 90) { selection.window?.isVisible != true }
            let live = try focusedCanvas()
            try wait("interactive draw", timeout: 60) { live.document?.canUndo == true }
            let rendered = live.document!.renderedImage()!.screenshotPNG()!
            try wait("interactive undo", timeout: 60) { live.document?.canRedo == true }
            try checkPNG(live.document!.renderedImage()!.screenshotPNG()!)
            try wait("interactive redo", timeout: 60) { live.document?.canUndo == true }
            precondition(live.document!.renderedImage()!.screenshotPNG() == rendered)
            try wait("interactive Escape", timeout: 60) { live.window?.isVisible != true }
            print("PASS interactive toolbar handoff, draw, undo, redo, Escape")
        }
        let overlay = try selectedOverlay(controller)
        try controls(overlay)[1].performClick(nil)
        let canvas = try focusedCanvas()
        guard let window = canvas.window, let handoff = canvas.document?.handoff else { throw Failure("no editor") }
        precondition(overlay.window?.isVisible != true && handoff.sourceDismissed && handoff.destinationFocused)
        precondition(handoff.selection.x == 192 && handoff.selection.y == 138)
        try checkPNG(canvas.document!.image.screenshotPNG()!)
        let buttons = try editorButtons(canvas)
        precondition(!buttons[0].isEnabled && !buttons[1].isEnabled)
        try draw(canvas, from: CGPoint(x: 22, y: 15), to: CGPoint(x: 105, y: 60))
        try draw(canvas, from: CGPoint(x: 145, y: 92), to: CGPoint(x: 235, y: 130))
        let marked = canvas.document!.renderedImage()!.screenshotPNG()!
        precondition(buttons[0].isEnabled && !buttons[1].isEnabled)
        precondition(window.performKeyEquivalent(with: command(6, on: window)))
        precondition(buttons[0].isEnabled && buttons[1].isEnabled)
        precondition(window.performKeyEquivalent(with: command(6, on: window, shift: true)))
        precondition(canvas.document!.renderedImage()!.screenshotPNG() == marked)
        buttons[0].performClick(nil)
        buttons[0].performClick(nil)
        try checkPNG(canvas.document!.renderedImage()!.screenshotPNG()!)
        buttons[1].performClick(nil)
        try draw(canvas, from: CGPoint(x: 225, y: 118), to: CGPoint(x: 96, y: 51))
        let branched = canvas.document!.renderedImage()!.screenshotPNG()!
        precondition(!buttons[1].isEnabled && branched != marked)
        if let path = ProcessInfo.processInfo.environment["FINEPIN_EDITOR_PREVIEW"], let view = window.contentView {
            view.layoutSubtreeIfNeeded()
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        }
        print("PASS crop and focus, undo/redo keys and buttons, branch after undo")

        window.miniaturize(nil)
        try wait("minimize editor") { window.isMiniaturized }
        controller.captureRegion()
        try wait("restore editor") { !window.isMiniaturized && window.isKeyWindow && window.firstResponder === canvas }
        precondition(canvas.document!.renderedImage()!.screenshotPNG() == branched)
        buttons[4].performClick(nil)
        let sheet = try saveSheet()
        precondition(!canvas.performKeyEquivalent(with: command(6, on: window)))
        sheet.cancel(nil)
        try wait("cancel editor save panel") { !sheet.isVisible && window.firstResponder === canvas }
        precondition(canvas.document!.renderedImage()!.screenshotPNG() == branched)
        let copy = try freshCopy(on: board, from: window) { buttons[5].performClick(nil) }
        precondition(copy == branched)
        print("PASS reentry restored editor, sheet cancelled without history loss, copy matched annotations")

        let region = try selectedOverlay(controller)
        region.keyDown(with: command(31, on: region.window!))
        let active = try focusedCanvas()
        let previous = Set(try files(in: folder))
        buttons[3].performClick(nil)
        precondition(active.window?.isVisible == true && active.document?.canUndo == false)
        try draw(active, from: CGPoint(x: 22, y: 15), to: CGPoint(x: 105, y: 60))
        let expected = active.document!.renderedImage()!.screenshotPNG()!
        try editorButtons(active)[3].performClick(nil)
        let outputs = Set(try files(in: folder)).subtracting(previous)
        guard outputs.count == 1, let output = outputs.first, try Data(contentsOf: output) == expected else {
            throw Failure("wrong editor file")
        }
        print("PASS Cmd+O region handoff, stale action ignored, direct save matched annotations")

        let rejected = try selectedOverlay(badFolder)
        try controls(rejected)[1].performClick(nil)
        let retry = try focusedCanvas()
        try draw(retry, from: CGPoint(x: 22, y: 15), to: CGPoint(x: 105, y: 60))
        try editorButtons(retry)[3].performClick(nil)
        try wait("editor save failure") { retry.window?.attachedSheet?.isVisible == true }
        retry.window?.attachedSheet?.defaultButtonCell?.performClick(nil)
        let picker = try saveSheet()
        precondition(retry.document?.canUndo == true)
        if interactive {
            let destination = folder.appendingPathComponent("Editor.png")
            fputs("Use Shift-Cmd-G to open \(folder.path), then save Editor.png within 120 seconds.\n", stderr)
            try wait("save editor output", timeout: 120) {
                retry.window?.isVisible != true && FileManager.default.fileExists(atPath: destination.path)
            }
            let bytes = try Data(contentsOf: destination)
            precondition(bytes == expected)
            print("PASS interactive editor Save As retry preserved PNG")
        } else {
            picker.cancel(nil)
            try wait("editor save retry cancellation") { !picker.isVisible && retry.window?.firstResponder === retry }
            precondition(retry.document!.renderedImage()!.screenshotPNG() == expected)
            try editorButtons(retry)[2].performClick(nil)
            precondition(retry.window?.isVisible != true)
            print("PASS save failure and retry cancellation retained edits, Cancel closed editor")
        }

        let preview = try selectedOverlay(controller, select: false)
        let combined = windowFixture()
        guard let targetPanel = preview.window else { throw Failure("missing target panel") }
        controller.presentWindowPreview(combined, outputScale: 2, on: preview.displayID)
        guard let fixed = targetPanel.contentView as? WindowActionsView,
              fixed.canvas.performKeyEquivalent(with: command(31, on: targetPanel)) else {
            throw Failure("window editor command was not handled")
        }
        let full = try focusedCanvas()
        precondition(full.document?.image === combined)
        precondition(preview.pixelScale == 1 && full.document?.scale == 2)
        full.select(.text)
        try clickTextCanvas(full, at: CGPoint(x: 20, y: 20))
        let draft = full.textInput!
        draft.insertText("Sample", replacementRange: draft.selectedRange())
        draft.cancelOperation(nil)
        guard let text = full.document?.markup.marks.first?.text, text.scale == 2,
              text.layout(style: ShapeStyle(width: 24)).size.height > 48 else {
            throw Failure("window composition scale was replaced by the 1x preview scale")
        }
        try editorButtons(full)[0].performClick(nil)
        print("PASS 2x window composition text retained its scale on a 1x overlay")
        let windowCopy = try freshCopy(on: board, from: full.window) { try editorButtons(full)[5].performClick(nil) }
        precondition(windowCopy == combined.screenshotPNG())
        print("PASS Cmd+O complete 801x243 window composition, white surround and shadow marker")

        let next = try selectedOverlay(controller)
        try controls(next)[1].performClick(nil)
        let close = try focusedCanvas()
        let count = board.changeCount
        let before = try files(in: folder)
        close.window?.performClose(nil)
        let after = try files(in: folder)
        precondition(close.window?.isVisible != true && board.changeCount == count && before == after)
        let final = try selectedOverlay(controller)
        try controls(final)[0].performClick(nil)
        print("PASS editor close without output and fresh session")
    }

    static func focusedCanvas() throws -> EditorCanvas {
        var result: EditorCanvas?
        try wait("focused editor canvas") {
            guard NSApp.isActive, let window = NSApp.keyWindow, window.identifier?.rawValue == "screenshot.editor",
                  let canvas = window.firstResponder as? EditorCanvas, canvas.document != nil else { return false }
            result = canvas
            return true
        }
        return result!
    }

    static func editorButtons(_ canvas: EditorCanvas) throws -> [NSButton] {
        guard let bars = canvas.superview?.subviews.compactMap({ $0 as? ShotToolbar }), bars.count == 3,
              let close = canvas.window?.standardWindowButton(.closeButton), close.accessibilityIdentifier() == "cancel" else {
            throw Failure("missing editor toolbar, history, outputs or native close")
        }
        let groups = bars.map { $0.subviews.compactMap { $0 as? NSButton } }
        let expected = [
            ["tool.rectangle", "tool.circle", "tool.line", "tool.arrow", "tool.highlighter", "tool.pen",
             "tool.mosaic", "tool.text", "tool.number", "tool.regionHighlight"],
            ["undo", "redo"], ["output.saveAs", "output.save", "output.copy"]
        ]
        for (group, ids) in zip(groups, expected) {
            guard group.map({ $0.accessibilityIdentifier() }) == ids else { throw Failure("editor button order") }
        }
        let outputs = groups[2]
        return groups[1] + [close, outputs[1], outputs[0], outputs[2]]
    }

    static func draw(_ canvas: EditorCanvas, from: CGPoint, to: CGPoint) throws {
        guard let viewport = canvas.viewport, let window = canvas.window else { throw Failure("no canvas geometry") }
        func event(_ kind: NSEvent.EventType, _ pixel: CGPoint) -> NSEvent {
            let point = CGPoint(x: viewport.frame.minX + pixel.x * viewport.scale,
                                y: viewport.frame.maxY - pixel.y * viewport.scale)
            return NSEvent.mouseEvent(with: kind, location: canvas.convert(point, to: nil), modifierFlags: [],
                                      timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        canvas.mouseDown(with: event(.leftMouseDown, from))
        canvas.mouseDragged(with: event(.leftMouseDragged, to))
        canvas.mouseUp(with: event(.leftMouseUp, to))
    }

    static func command(_ code: UInt16, on window: NSWindow, shift: Bool = false) -> NSEvent {
        let key = code == 6 ? "z" : "o"
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.command, .shift] : .command,
                                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
    }

    static func windowFixture() -> CGImage {
        let context = CGContext(data: nil, width: 801, height: 243, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 801, height: 243))
        context.setFillColor(gray: 0.7, alpha: 1)
        context.fill(CGRect(x: 8, y: 4, width: 780, height: 230))
        context.setFillColor(colors[2].cgColor)
        context.fill(CGRect(x: 16, y: 16, width: 755, height: 200))
        return context.makeImage()!
    }
}
