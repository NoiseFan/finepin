import AppKit

@main
@MainActor
struct SelectionSizeInputTest {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
    }

    private struct Failure: Error { let detail: String }

    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        do {
            try verify()
        } catch {
            print("FAIL selection size input \(error)")
            exit(1)
        }
    }

    private static func verify() throws {
        let panel = Panel(contentRect: CGRect(x: 0, y: 0, width: 256, height: 144),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let control = SelectionSizeControl()
        control.setFrameOrigin(CGPoint(x: 50, y: 60))
        panel.contentView?.addSubview(control)
        control.show(CGSize(width: 224, height: 144), newSelection: true)
        var commits: [String] = []
        control.onCommit = { axis, value in commits.append("\(axis)=\(Int(value))") }
        control.onFinish = { panel.makeFirstResponder(nil) }
        let fields = control.subviews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
        guard fields.count == 2 else { throw Failure(detail: "missing width or height") }

        func click(_ target: NSView, at point: CGPoint) throws {
            func mouse(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                   context: nil, eventNumber: 7, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
            }
            guard !panel.isVisible, panel.contentView?.hitTest(point) === target,
                  let down = mouse(.leftMouseDown), let up = mouse(.leftMouseUp) else {
                throw Failure(detail: "unexpected click target")
            }
            // AppKit may install the field editor after hit testing, before mouseDown.
            if let field = target as? NSTextField {
                guard field.currentEditor() == nil, panel.makeFirstResponder(field),
                      let editor = field.currentEditor(), panel.firstResponder === editor else {
                    throw Failure(detail: "first activation")
                }
            }
            // A native text cell may track until mouse-up. Only this hidden process receives it.
            NSApp.postEvent(up, atStart: true)
            target.mouseDown(with: down)
            if let release = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
                target.mouseUp(with: release)
            }
            guard !panel.isVisible else { throw Failure(detail: "unexpected presentation") }
        }

        func activate(_ field: NSTextField, fraction: CGFloat) throws -> NSTextView {
            // Use the pre-clipping 32 pt slots, including the half-point inside each edge.
            let left: CGFloat = field === fields[0] ? 9 : 63
            let point = control.convert(CGPoint(x: left + 32 * fraction, y: 12.5), to: nil)
            try click(field, at: point)
            guard let editor = field.currentEditor() as? NSTextView, panel.firstResponder === editor else {
                throw Failure(detail: "lost focus")
            }
            return editor
        }

        let width = fields[0], height = fields[1]
        for (field, original) in [(width, "224"), (height, "144")] {
            for fraction: CGFloat in [0.5, 0.25, 0.75, 0.5 / 32, 31.5 / 32] {
                let editor = try activate(field, fraction: fraction)
                let range = editor.selectedRange()
                editor.insertText("2", replacementRange: range)
                guard range == NSRange(location: 0, length: original.utf16.count), editor.string == "2" else {
                    throw Failure(detail: "initial=\(original) x=\(fraction) range=\(range) expected=2 actual=\(editor.string)")
                }
                // Put the caret at the opposite end before the second click, so a no-op cannot pass.
                editor.setSelectedRange(NSRange(location: 0, length: 0))
                let point = field.convert(CGPoint(x: field.bounds.width * 0.85, y: field.bounds.midY), to: nil)
                try click(editor, at: point)
                guard field.currentEditor() === editor, editor.selectedRange() == NSRange(location: 1, length: 0) else {
                    throw Failure(detail: "second click expected={1, 0} actual=\(editor.selectedRange())")
                }
                editor.insertText("3", replacementRange: editor.selectedRange())
                guard editor.string == "23" else { throw Failure(detail: "editing caret") }
                editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
                guard field.currentEditor() == nil, field.stringValue == original, commits.isEmpty else {
                    throw Failure(detail: "Escape must discard the draft")
                }
                print("PASS initial=\(original) x=\(fraction) range=\(range) replace, edit and Escape")
            }
        }

        let editor = try activate(width, fraction: 0.5)
        editor.insertText("400", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        guard let next = height.currentEditor() as? NSTextView, next.selectedRange() == NSRange(location: 0, length: 3),
              commits == ["width=400"] else { throw Failure(detail: "Tab commits=\(commits)") }
        next.insertText("300", replacementRange: next.selectedRange())
        next.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        guard !control.isEditing, commits == ["width=400", "height=300"] else {
            throw Failure(detail: "Return commits=\(commits)")
        }
        print("PASS Tab and Return commits=\(commits)")
    }
}
