import AppKit

// The embedded canvas shares text editing with Quick Actions. No capture
// controller or desktop overlay is linked into these hidden-window checks.
final class SelectionOverlayView: NSView {
    func drawSelectionHandles(in rect: CGRect) {}
}

@main @MainActor
struct IMEChecks {
    struct DisabledBoard {
        enum Kind { case string }
        func string(forType: Kind) -> String? { nil }
        func clearContents() {}
        func setString(_ string: String, forType: Kind) -> Bool { false }
    }
    static let board = DisabledBoard()

    struct Failure: Error {
        let stage: String
        let line: Int
    }

    static func check(_ ok: Bool, _ stage: String, line: Int = #line) throws {
        guard ok else { throw Failure(stage: stage, line: line) }
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        do {
            for embedded in [false, true] {
                for step in [false, true] {
                    for direct in [false, true] {
                        try autoreleasepool { try exercise(embedded: embedded, step: step, direct: direct) }
                    }
                }
            }
        } catch {
            print("FAIL IME cancellation", error)
            exit(1)
        }
    }

    static func escape(_ input: AnnotationTextView, window: NSWindow) throws {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                           timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                           characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                           isARepeat: false, keyCode: 53) else {
            throw Failure(stage: "local Escape", line: #line)
        }
        input.keyDown(with: event)
    }

    static func exercise(embedded: Bool, step: Bool, direct: Bool) throws {
        let name = "embedded=\(embedded) step=\(step) directCancel=\(direct)"
        print("START", name)
        let bounds = CGRect(x: 0, y: 0, width: 520, height: 400)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 520, height: 400, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage() else { throw Failure(stage: "fixture", line: #line) }
        let window = NSWindow(contentRect: bounds, styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let canvas = EditorCanvas(frame: bounds)
        canvas.embedded = embedded
        window.contentView = canvas
        canvas.document = EditorDocument(crop: image)
        let anchor = CGPoint(x: 80, y: 100)
        if step {
            canvas.select(.number)
            let badge = StepAnnotation(number: 1, center: anchor, scale: 1)
            let mark = ShapeMark(step: badge, style: canvas.currentStyle)
            canvas.document?.markup.commit(mark, replacing: nil)
            canvas.beginStep()
        } else {
            canvas.select(.text)
            canvas.beginText(PendingText(originalID: nil, origin: anchor, content: "",
                                         selection: NSRange(location: 0, length: 0), style: canvas.currentStyle))
        }
        guard let field = canvas.textInput, let before = canvas.document,
              let original = before.outputPNG() else { throw Failure(stage: "draft", line: #line) }
        let history = try before.markup.history()
        var commits = 0
        canvas.beforeTextCommit = { commits += 1 }
        let text = "🙂A🚀B"
        let range = NSRange(location: 3, length: 2)
        field.insertText(text, replacementRange: field.selectedRange())
        field.setSelectedRange(range)
        field.setMarkedText("p", selectedRange: NSRange(location: 1, length: 0), replacementRange: range)
        field.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0), replacementRange: field.markedRange())
        try check(field.hasMarkedText() && field.string == "🙂ApinB", "marked replacement")
        try check(field.confirmed.content == text && field.confirmed.selection == range, "confirmed snapshot")
        try check(!canvas.finishText() && window.firstResponder === field, "composition blocks commit")

        if direct { field.cancelOperation(nil) } else { try escape(field, window: window) }
        try check(!field.hasMarkedText() && field.string == text && field.selectedRange() == range,
                  "restored UTF-16 selection actual=\(field.selectedRange()) marked=\(field.hasMarkedText())")
        try check(canvas.textInput === field && window.firstResponder === field && commits == 0, "retained draft focus")
        let after = try canvas.document?.markup.history()
        try check(after?.undoCount == history.undoCount && after?.redoCount == history.redoCount &&
                  canvas.document?.markup.marks == before.markup.marks && canvas.document?.outputPNG() == original,
                  "no history or pixel change")

        field.insertText("X", replacementRange: field.selectedRange())
        try check(field.string == "🙂AXB" && field.selectedRange() == NSRange(location: 4, length: 0), "continued typing")
        try escape(field, window: window)
        try check(canvas.textInput == nil && window.firstResponder === canvas && commits == 1, "second Escape commits once")
        guard let result = canvas.document, let mark = result.markup.marks.first,
              let output = result.outputPNG() else { throw Failure(stage: "output", line: #line) }
        let content = step ? mark.step?.comment : mark.text?.content
        let committed = try result.markup.history()
        try check(content == "🙂AXB" && committed.undoCount == history.undoCount + 1 &&
                  result.markup.marks.count == 1 && result.markup.selected == 0 && output != original, "committed mark")
        canvas.document?.undo()
        try check(canvas.document?.markup.marks == before.markup.marks && canvas.document?.outputPNG() == original, "undo")
        canvas.document?.redo()
        try check(canvas.document?.markup.marks == result.markup.marks && canvas.document?.outputPNG() == output, "redo")
        try check(!window.isVisible && !NSApp.isActive, "fixture hidden")
        print("PASS", name, "restored={3,2} commits=\(commits) history=\(history.undoCount)->\(committed.undoCount)")
    }
}
