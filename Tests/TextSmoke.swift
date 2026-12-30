import AppKit

extension RegionToolbarSmoke {
    private static func selectText(in view: SelectionOverlayView) throws {
        let toolbar = view.subviews.compactMap { $0 as? ShotToolbar }.first
        guard let button = toolbar?.subviews.first(where: { $0.accessibilityIdentifier() == "tool.text" }) as? NSButton
        else { throw Failure("no text tool") }
        button.performClick(nil)
    }

    static func exerciseText(_ controller: RegionCaptureController, board: NSPasteboard,
                             folder: URL, interactive: Bool) throws {
        let quick = try selectedOverlay(controller)
        try selectText(in: quick)
        quick.layoutSubtreeIfNeeded()
        let canvas = quick.canvas!
        try clickTextCanvas(canvas, at: CGPoint(x: 12, y: 10))
        guard let input = canvas.textInput, input.window?.firstResponder === input else { throw Failure("new text focus") }
        let value = "A🙂B\nHello"
        input.insertText(value, replacementRange: input.selectedRange())
        input.setSelectedRange(NSRange(location: 1, length: 2))
        let stylePanel = quick.subviews.compactMap { $0 as? ShapeStyleControls }.first!
        let blue = stylePanel.subviews.compactMap { $0 as? NSButton }.first { $0.tag == 0x008EF7 }!
        blue.performClick(nil)
        guard let dial = stylePanel.subviews.first(where: { $0.accessibilityIdentifier() == "text.width" }) else {
            throw Failure("no text size dial")
        }
        _ = dial.accessibilityPerformIncrement()
        _ = dial.accessibilityPerformIncrement()
        guard input.style == ShapeStyle(rgb: 0x008EF7, width: 26), input.window?.firstResponder === input,
              input.selectedRange() == NSRange(location: 1, length: 2) else { throw Failure("style lost text selection") }
        try capturePreview(quick, key: "FINEPIN_TEXT_PREVIEW")
        if interactive {
            fputs("Open Editor and type X. If marked, Escape to restore the emoji, then X and Return. Finally Escape.\n", stderr)
            try wait("interactive text handoff", timeout: 90) { quick.window?.isVisible != true }
        } else { try controls(quick)[1].performClick(nil) }
        let live = try focusedInput()
        guard let editor = live.superview as? EditorCanvas, live.string == value,
              live.selectedRange() == NSRange(location: 1, length: 2),
              editor.document?.canUndo == false, editor.document?.handoff?.focus == .annotationInput else {
            throw Failure("draft or UTF-16 selection lost")
        }
        try capturePreview(editor.superview!, key: "FINEPIN_TEXT_EDITOR_PREVIEW")
        if interactive {
            try wait("interactive first input", timeout: 90) { live.string != value }
            let requiredMarked = ProcessInfo.processInfo.environment["FINEPIN_REQUIRE_COMPOSITION"] == "1"
            guard live.string == "AXB\nHello" || (requiredMarked && live.string == "AxB\nHello") else {
                throw Failure("first replacement missed selected emoji")
            }
            if requiredMarked && !live.hasMarkedText() { throw Failure("active input source did not produce marked text") }
            if live.hasMarkedText() {
                try wait("interactive composition cancellation", timeout: 90) { !live.hasMarkedText() }
                guard live.string == value, live.selectedRange() == NSRange(location: 1, length: 2),
                      live.window?.firstResponder === live else {
                    throw Failure("Escape lost confirmed content or original selection")
                }
                print("PASS native marked replacement cancelled to original emoji and range")
                try wait("interactive text confirmation", timeout: 90) { !live.hasMarkedText() && live.string != value }
            }
            guard live.string == "AXB\nHello", !live.hasMarkedText() else { throw Failure("first replacement not confirmed") }
            try wait("interactive commit", timeout: 90) { editor.textInput == nil }
        } else {
            live.insertText("X", replacementRange: live.selectedRange())
            live.cancelOperation(nil)
        }
        guard let document = editor.document, editor.textInput == nil, document.markup.marks.count == 1,
              document.markup.marks[0].text?.content == "AXB\nHello", editor.window?.firstResponder === editor else {
            throw Failure("draft did not commit once")
        }
        let controls = try editorButtons(editor)
        controls[0].performClick(nil)
        guard editor.document?.markup.marks.isEmpty == true else { throw Failure("undo did not remove text") }
        controls[1].performClick(nil)
        let png = try freshCopy(on: board, from: editor.window) { controls[5].performClick(nil) }
        try TextOutputReference.verify(png)
        print("PASS multiline text handoff, UTF16 replacement, focus, style, single-step history, fresh PNG")
        try exerciseEarlyEdits(image: document.image, folder: folder, board: board)
        try exerciseTextCommands(controller, board: board)
        try exerciseComposition(controller)
        try exerciseMixedText(controller)
        try exerciseTextOutput(controller, board: board, folder: folder)
    }

    static func focusedInput() throws -> AnnotationTextView {
        var input: AnnotationTextView?
        try wait("editor text first responder") {
            guard let window = NSApp.keyWindow, window.identifier?.rawValue == "screenshot.editor",
                  let draft = window.firstResponder as? AnnotationTextView,
                  let canvas = draft.superview as? EditorCanvas, canvas.document?.handoff != nil else { return false }
            input = draft
            return true
        }
        return input!
    }

    static func clickTextCanvas(_ canvas: EditorCanvas, at pixel: CGPoint, count: Int = 1) throws {
        guard let viewport = canvas.viewport, let window = canvas.window else { throw Failure("no text canvas") }
        let point = CGPoint(x: viewport.frame.minX + pixel.x * viewport.scale,
                            y: viewport.frame.maxY - pixel.y * viewport.scale)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
                              timestamp: 0, windowNumber: window.windowNumber, context: nil,
                              eventNumber: 0, clickCount: count, pressure: 1)!
        }
        canvas.mouseDown(with: event(.leftMouseDown))
        canvas.mouseUp(with: event(.leftMouseUp))
    }


}

extension RegionToolbarSmoke {
    static func beginTextFixture(_ controller: RegionCaptureController) throws -> (SelectionOverlayView, EditorCanvas, AnnotationTextView) {
        let view = try selectedOverlay(controller)
        try selectText(in: view)
        view.layoutSubtreeIfNeeded()
        guard let canvas = view.canvas else { throw Failure("no text canvas") }
        try clickTextCanvas(canvas, at: CGPoint(x: 12, y: 10))
        guard let input = canvas.textInput, input.style == ShapeStyle(width: 24),
              input.window?.firstResponder === input else { throw Failure("new draft default or focus") }
        return (view, canvas, input)
    }

    static func press(_ code: UInt16, _ key: String, in field: AnnotationTextView) throws {
        guard let window = field.window else { throw Failure("missing input window") }
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                     timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                     characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
        guard window.performKeyEquivalent(with: event) else { throw Failure("unhandled text command \(key)") }
    }

    static func exerciseEarlyEdits(image: CGImage, folder: URL, board: NSPasteboard) throws {
        for undo in [false, true] {
            var markup = ShapeMarkup()
            markup.tool = .text
            let draft = PendingText(originalID: nil, origin: CGPoint(x: 8, y: 12), content: "A🙂B",
                                    selection: NSRange(location: 1, length: 2), style: markup.style)
            let source = try EditorSource(sessionID: UUID(), image: image, markup: markup, draft: draft)
            let host = ScreenshotEditor(source: source, directory: folder, clipboard: board, screen: .main)
            defer { host.discard() }
            host.bringForward()
            var field: AnnotationTextView?
            try wait("pre-accept text focus") {
                field = NSApp.keyWindow?.firstResponder as? AnnotationTextView
                return field != nil && NSApp.isActive
            }
            guard let field, let canvas = field.superview as? EditorCanvas, canvas.document?.handoff == nil else {
                throw Failure("fixture did not stop before handoff acceptance")
            }
            field.insertText("Z", replacementRange: field.selectedRange())
            if undo { try press(6, "z", in: field) } else { field.cancelOperation(nil) }
            try host.accept(sourceDismissed: true)
            guard canvas.textInput == nil, canvas.document?.handoff?.focus == .annotationInput,
                  canvas.document?.canRedo == undo else { throw Failure("early history was lost") }
            if undo { try editorButtons(canvas)[1].performClick(nil) }
            guard canvas.document?.markup.marks.first?.text?.content == "AZB",
                  try canvas.document?.markup.history().undoCount == 1 else { throw Failure("early commit was lost") }
        }
        print("PASS agreed text responder and early commit / undo / redo survived acknowledgement")
    }

    static func exerciseTextCommands(_ controller: RegionCaptureController, board: NSPasteboard) throws {
        let (view, canvas, field) = try beginTextFixture(controller)
        field.insertText("  ", replacementRange: field.selectedRange())
        try clickTextCanvas(canvas, at: CGPoint(x: 20, y: 12))
        guard let input = canvas.textInput, input !== field, !canvas.document!.canUndo else {
            throw Failure("empty draft added history")
        }
        input.insertText("CFR", replacementRange: input.selectedRange())
        input.insertNewline(nil)
        input.insertText("A🙂B", replacementRange: input.selectedRange())
        let multiline = "CFR\nA🙂B"
        guard input.string == multiline else { throw Failure("Return or literal text lost") }
        try press(0, "a", in: input)
        for (code, key) in [(UInt16(8), "c"), (UInt16(7), "x")] {
            let sentinel = UUID().uuidString
            board.clearContents()
            guard board.setString(sentinel, forType: .string), board.string(forType: .string) == sentinel else {
                throw Failure("failed to seed text sentinel")
            }
            let before = board.changeCount
            try press(code, key, in: input)
            guard board.changeCount > before, board.string(forType: .string) == multiline,
                  board.data(forType: .png) == nil else { throw Failure("Cmd+\(key) did not write fresh text") }
            if key == "c" {
                guard input.string == multiline, input.selectedRange().length == multiline.utf16.count else {
                    throw Failure("copy changed selection")
                }
            }
        }
        guard input.string.isEmpty, input.window?.firstResponder === input else { throw Failure("Cmd+X lost focus or retained text") }
        try press(9, "v", in: input)
        try press(1, "s", in: input)
        guard input.string == multiline, input.window?.attachedSheet == nil, !canvas.document!.canUndo else {
            throw Failure("Cmd+V or save-key isolation")
        }
        let buttons = view.subviews.compactMap { $0 as? ShotToolbar }.first!.subviews.compactMap { $0 as? NSButton }
        try press(6, "z", in: input)
        guard canvas.document?.canRedo == true, canvas.textInput == nil, canvas.document!.markup.marks.isEmpty else {
            throw Failure("undo must remove the entire draft")
        }
        buttons.first { $0.accessibilityIdentifier() == "redo" }!.performClick(nil)
        try clickTextCanvas(canvas, at: CGPoint(x: 30, y: 22), count: 2)
        guard let edit = canvas.textInput, edit.string == multiline else { throw Failure("double-click did not reopen") }
        try press(0, "a", in: edit)
        try press(7, "x", in: edit)
        edit.cancelOperation(nil)
        guard canvas.document!.markup.marks.isEmpty else { throw Failure("cleared reedit must delete") }
        buttons.first { $0.accessibilityIdentifier() == "undo" }!.performClick(nil)
        guard canvas.document!.markup.marks.first?.text?.content == multiline else { throw Failure("undo clear lost text") }
        let before = try canvas.document!.markup.history().undoCount
        canvas.styleTracking(true)
        canvas.setStyle(ShapeStyle(width: 30))
        canvas.setStyle(ShapeStyle(width: 42))
        canvas.styleTracking(false)
        guard try canvas.document!.markup.history().undoCount == before + 1,
              canvas.document!.markup.marks[0].style.width == 42 else { throw Failure("continuous size wrote multiple steps") }
        buttons.first { $0.accessibilityIdentifier() == "undo" }!.performClick(nil)
        guard canvas.document!.markup.marks[0].style.width == 24 else { throw Failure("undo size removed text") }
        canvas.deleteSelection()
        guard canvas.document!.markup.marks.isEmpty else { throw Failure("Delete did not remove selected text") }
        try controls(view)[0].performClick(nil)
        print("PASS actual text first responder Cmd+A/C/X/V/S/Z, multiline, reedit, clear, one-step size and deletion")
    }

    static func exerciseMixedText(_ controller: RegionCaptureController) throws {
        let quick = try selectedOverlay(controller)
        let canvas = try chooseRectangle(quick)
        try draw(canvas, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 190, y: 120))
        let buttons = quick.subviews.compactMap { $0 as? ShotToolbar }.first!.subviews.compactMap { $0 as? NSButton }
        try selectText(in: quick)
        try clickTextCanvas(canvas, at: CGPoint(x: 30, y: 30))
        canvas.textInput!.insertText("A🙂B", replacementRange: canvas.textInput!.selectedRange())
        guard let arrow = buttons.first(where: { $0.accessibilityIdentifier() == "tool.arrow" }) else {
            throw Failure("missing arrow tool")
        }
        arrow.performClick(nil)
        try draw(canvas, from: CGPoint(x: 50, y: 90), to: CGPoint(x: 170, y: 90))
        let initial = canvas.document!.markup.marks
        guard initial.count == 3, let prior = initial[1].text, initial[0].rect != nil,
              case .arrow = initial[2].geometry else { throw Failure("unexpected mixed layer stack") }
        try clickTextCanvas(canvas, at: CGPoint(x: 36, y: 40))
        guard canvas.selectedTool == .text, canvas.document!.markup.selected == 1 else { throw Failure("text selection across tools") }
        try clickTextCanvas(canvas, at: CGPoint(x: 36, y: 40), count: 2)
        canvas.textInput!.setSelectedRange(NSRange(location: 1, length: 2))
        try controls(quick)[1].performClick(nil)
        let input = try focusedInput()
        guard input.originalID == prior.id, let editor = input.superview as? EditorCanvas else { throw Failure("lost edit target") }
        input.insertText("X", replacementRange: input.selectedRange())
        input.cancelOperation(nil)
        let updated = editor.document!.markup.marks
        guard updated.count == 3, updated[0] == initial[0], updated[2] == initial[2],
              updated[1].text?.content == "AXB", updated[1].text?.id == prior.id else { throw Failure("reedit layer changed") }
        try editorButtons(editor)[0].performClick(nil)
        guard editor.document!.markup.marks == initial else { throw Failure("undo reedit changed layers") }
        editor.window?.close()
        print("PASS mixed rectangle/text/arrow reedit retained ID and layer order through handoff and Undo")
    }

    static func exerciseComposition(_ controller: RegionCaptureController) throws {
        let (view, canvas, input) = try beginTextFixture(controller)
        input.insertText("A🙂B", replacementRange: input.selectedRange())
        let range = NSRange(location: 1, length: 2)
        input.setSelectedRange(range)
        let previous = input.frame.width
        let automatic = NSRange(location: NSNotFound, length: 0)
        input.setMarkedText("p", selectedRange: NSRange(location: 1, length: 0), replacementRange: automatic)
        input.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0), replacementRange: automatic)
        input.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: automatic)
        guard !input.hasMarkedText(), input.string == "A🙂B", input.selectedRange() == range else {
            throw Failure("empty composition did not restore the original selection")
        }
        input.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0), replacementRange: automatic)
        input.insertText("拼", replacementRange: automatic)
        guard !input.hasMarkedText(), input.string == "A拼B" else { throw Failure("IME confirmation lost replacement") }
        input.setSelectedRange(NSRange(location: 1, length: 1))
        input.insertText("🙂", replacementRange: input.selectedRange())
        input.setSelectedRange(range)
        input.setMarkedText("pinyinzifuchuan", selectedRange: NSRange(location: 14, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        guard input.hasMarkedText(), input.frame.width > previous, canvas.pendingText?.content == "A🙂B",
              canvas.pendingText?.selection == range else { throw Failure("marked composition displaced confirmed state") }
        try press(6, "z", in: input)
        guard input.hasMarkedText() && !canvas.document!.canUndo else { throw Failure("undo interrupted composition") }
        try controls(view)[1].performClick(nil)
        let live = try focusedInput()
        guard live.string == "A🙂B", live.selectedRange() == range, !live.hasMarkedText() else {
            throw Failure("composition leaked into handoff")
        }
        let oldFrame = live.frame
        live.window!.setContentSize(NSSize(width: 800, height: 620))
        live.window!.contentView!.layoutSubtreeIfNeeded()
        guard live.frame.width > oldFrame.width, live.selectedRange() == range else { throw Failure("zoom lost selection") }
        live.window?.close()
        print("PASS controlled NSTextView composition snapshot, UTF16 selection, resize with focus")
    }

    static func exerciseTextOutput(_ controller: RegionCaptureController, board: NSPasteboard, folder: URL) throws {
        let (view, canvas, input) = try beginTextFixture(controller)
        input.insertText("AXB\nHello", replacementRange: input.selectedRange())
        canvas.setStyle(ShapeStyle(rgb: 0x007AFF, width: 26))
        let buttons = try controls(view)
        buttons[3].performClick(nil)
        let sheet = try saveSheet()
        sheet.cancel(nil)
        try wait("text save cancellation") { !sheet.isVisible && canvas.window?.firstResponder === canvas }
        guard canvas.document?.canUndo == true, canvas.textInput == nil else { throw Failure("save cancellation lost text") }
        let filesBefore = Set(try files(in: folder))
        buttons[2].performClick(nil)
        let output = Set(try files(in: folder)).subtracting(filesBefore)
        guard output.count == 1, let file = output.first else { throw Failure("missing text file") }
        defer { try? FileManager.default.removeItem(at: file) }
        let saved = try Data(contentsOf: file)
        try TextOutputReference.verify(saved)
        let bad = RegionCaptureController(outputDirectory: file, regionClipboard: board)
        defer { bad.cleanupForTermination() }
        let (retryView, retryCanvas, retryInput) = try beginTextFixture(bad)
        retryInput.insertText("AXB\nHello", replacementRange: retryInput.selectedRange())
        retryCanvas.setStyle(ShapeStyle(rgb: 0x007AFF, width: 26))
        let retryButtons = try controls(retryView)
        retryButtons[2].performClick(nil)
        try wait("retained text failure") { retryView.window?.attachedSheet?.isVisible == true }
        retryView.window?.attachedSheet?.defaultButtonCell?.performClick(nil)
        let retrySheet = try saveSheet()
        retrySheet.cancel(nil)
        try wait("text retry") { !retrySheet.isVisible && retryView.window?.firstResponder === retryCanvas }
        guard retryCanvas.document?.canUndo == true else { throw Failure("retry history lost") }
        let copied = try freshCopy(on: board, from: retryView.window) { retryButtons[4].performClick(nil) }
        guard copied == saved else { throw Failure("retry produced different text") }
        print("PASS new text output committed before Save As, cancellation and failed save kept history, retry matched PNG")
    }
}
