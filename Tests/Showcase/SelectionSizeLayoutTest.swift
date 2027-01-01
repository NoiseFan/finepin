import AppKit

// Inspect AppKit's actual field editor without presenting a window or sending input.
@main
@MainActor
enum SelectionSizeLayoutTest {
    private struct Failure: Error { let detail: String }

    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        do {
            try verify()
        } catch {
            print("FAIL size layout \(error)")
            exit(1)
        }
    }

    private static func verify() throws {
        guard let language = CommandLine.arguments.last, let active = Bundle.main.preferredLocalizations.first,
              language == "(\(active))" else { throw Failure(detail: "unexpected test language") }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 220, height: 100),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let control = SelectionSizeControl()
        control.setFrameOrigin(CGPoint(x: 40, y: 50))
        window.contentView?.addSubview(control)
        control.show(CGSize(width: 400, height: 300), newSelection: true)
        let fields = control.subviews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
        guard fields.count == 2 else { throw Failure(detail: "expected both editable fields") }
        var failures = 0
        for field in fields {
            let axis = field.accessibilityIdentifier()
            let original = field.stringValue
            try checkTargets(control, fields: fields)
            guard !window.isVisible, window.makeFirstResponder(field),
                  let editor = field.currentEditor() as? NSTextView,
                  let manager = editor.layoutManager, let container = editor.textContainer,
                  editor.selectedRange() == NSRange(location: 0, length: original.utf16.count) else {
                throw Failure(detail: "\(axis) focus or initial selection")
            }
            try checkTargets(control, fields: fields)
            print("FIELD \(axis) label=\(field.accessibilityLabel() ?? "") size=\(field.bounds.size) "
                  + "container=\(container.containerSize) padding=\(container.lineFragmentPadding)")

            func inspect(_ value: String, selection: NSRange, long: Bool = false) throws {
                if editor.string != value { editor.string = value }
                editor.setSelectedRange(selection)
                manager.ensureLayout(for: container)
                editor.scrollRangeToVisible(selection)
                let glyphs = manager.glyphRange(for: container)
                guard !window.isVisible, window.firstResponder === editor, field.currentEditor() === editor,
                      editor.string == value, editor.selectedRange() == selection, glyphs.length == value.utf16.count else {
                    throw Failure(detail: "\(axis) value, focus or selection changed")
                }
                var lines = 0
                manager.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, _, _ in lines += 1 }
                let visible = editor.visibleRect.intersection(editor.convert(field.bounds, from: field))
                // Long text must scroll to the caret. Short drafts must be visible in full.
                let checked = long ? NSRange(location: selection.location == 0 ? 0 : glyphs.length - 1, length: 1) : glyphs
                let origin = editor.textContainerOrigin
                let ink = manager.boundingRect(forGlyphRange: checked, in: container)
                    .offsetBy(dx: origin.x, dy: origin.y)
                let matches = lines == 1 && !ink.isEmpty && visible.contains(ink)
                print("\(matches ? "PASS" : "FAIL") \(axis) value=\(value) selection=\(selection) "
                      + "lines=\(lines) glyphBounds=\(ink) visible=\(visible)")
                if !matches { failures += 1 }
            }

            try inspect(original, selection: editor.selectedRange())
            for value in ["abc", "4", "45", "450", "350", "800", "888", "1.5"] {
                try inspect(value, selection: NSRange(location: value.utf16.count, length: 0))
            }
            try inspect("abc", selection: NSRange(location: 0, length: 3))
            let overflow = String(repeating: "9", count: 22)
            for location in [overflow.utf16.count, 0] {
                try inspect(overflow, selection: NSRange(location: location, length: 0), long: true)
            }
            try inspect("450", selection: NSRange(location: 0, length: 3))
            failures += try checkClipping(field, editor: editor, in: control, window: window)
            control.discardEditing()
            guard field.currentEditor() == nil, field.stringValue == original else {
                throw Failure(detail: "\(axis) did not restore")
            }
        }
        try checkTabOrder(control, fields: fields, window: window)
        failures += try checkStaticLayout(control, window: window)
        guard failures == 0 else { throw Failure(detail: "\(failures) wrapped or clipped drafts") }
    }

    private static func checkTargets(_ control: SelectionSizeControl, fields: [NSTextField]) throws {
        guard let lock = control.subviews.compactMap({ $0 as? NSButton }).first else {
            throw Failure(detail: "missing lock")
        }
        // Original 400 × 300 slots, independent of the new clipping frames.
        func check(_ x: CGFloat, _ expected: NSView) throws {
            let point = control.convert(CGPoint(x: x, y: 12.5), to: control.superview)
            guard control.hitTest(point) === expected else { throw Failure(detail: "wrong hit at x=\(x)") }
        }
        for (field, left) in zip(fields, [CGFloat(9), 63]) {
            let target: NSView = field.currentEditor() ?? field
            for offset: CGFloat in [0, 0.5, 1, 16, 31, 31.5] { try check(left + offset, target) }
        }
        for x: CGFloat in [41, 41.5, 42, 52, 62, 62.5] { try check(x, lock) }
        for x: CGFloat in [8.5, 95, 95.5] { try check(x, control) }
    }

    private static func checkTabOrder(_ control: SelectionSizeControl, fields: [NSTextField], window: NSWindow) throws {
        fields[0].selectText(nil)
        for (source, destination, command) in [(fields[0], fields[1], #selector(NSResponder.insertTab(_:))),
                                               (fields[1], fields[0], #selector(NSResponder.insertBacktab(_:)))] {
            guard let editor = source.currentEditor() as? NSTextView,
                  control.control(source, textView: editor, doCommandBy: command),
                  source.currentEditor() == nil, let next = destination.currentEditor() as? NSTextView,
                  next !== editor, window.firstResponder === next, next.selectedRange() == NSRange(location: 0, length: 3)
            else { throw Failure(detail: "lost focus or selection after \(command)") }
            try checkTargets(control, fields: fields)
        }
        control.discardEditing()
    }

    private static func render(_ control: SelectionSizeControl, scale: Int) throws -> NSBitmapImageRep {
        control.layoutSubtreeIfNeeded()
        guard control.window?.isVisible == false, let image = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(control.bounds.width) * scale,
            pixelsHigh: Int(control.bounds.height) * scale, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { throw Failure(detail: "hidden control bitmap") }
        image.size = control.bounds.size
        control.cacheDisplay(in: control.bounds, to: image)
        return image
    }

    private static func checkStaticLayout(_ control: SelectionSizeControl, window: NSWindow) throws -> Int {
        var failures = 0
        let sizes: [(CGFloat, CGFloat)] = [(1, 8), (400, 300), (450, 350), (888, 999), (1920, 1080),
                                          (3840, 2160), (3840, 300), (400, 2160), (599.99, 123.87)]
        for (w, h) in sizes {
            let size = CGSize(width: w, height: h)
            control.show(size, newSelection: true)
            // Recreate the original unedited slots with ordinary AppKit fields,
            // independent of the custom cell and its editor clipping margins.
            let reference = SelectionSizeControl()
            window.contentView?.addSubview(reference)
            defer { reference.removeFromSuperview() }
            reference.show(size, newSelection: true)
            let font = NSFont.systemFont(ofSize: 14, weight: .semibold)
            var x: CGFloat = 9
            for (id, value) in [("selection.width", w), ("selection.height", h)] {
                guard let field = reference.subviews.first(where: { $0.accessibilityIdentifier() == id }) else {
                    throw Failure(detail: "missing reference field")
                }
                let text = SelectionSize.pointText(value)
                let width = max(28, ceil((text as NSString).size(withAttributes: [.font: font]).width)) + 4
                let plain = NSTextField(frame: CGRect(x: x, y: 4, width: width, height: 17))
                plain.isBordered = false
                plain.drawsBackground = false
                plain.focusRingType = .none
                plain.alignment = .center
                plain.font = font
                plain.textColor = .white
                plain.usesSingleLineMode = true
                plain.cell?.isScrollable = true
                plain.stringValue = text
                reference.replaceSubview(field, with: plain)
                x += width + 22
            }
            for scale in [1, 2] {
                let expected = try render(reference, scale: scale)
                let actual = try render(control, scale: scale)
                guard expected.pixelsWide == actual.pixelsWide, expected.pixelsHigh == actual.pixelsHigh,
                      let a = actual.bitmapData, let b = expected.bitmapData else { throw Failure(detail: "changed geometry") }
                let same = (0..<actual.pixelsHigh).allSatisfy { y in
                    memcmp(a + y * actual.bytesPerRow, b + y * expected.bytesPerRow, actual.pixelsWide * 4) == 0
                }
                if !same { failures += 1 }
                print("\(same ? "PASS" : "FAIL") idle size=\(size) scale=\(scale) exact=\(same)")
            }
            if w == 3840 && h == 2160 {
                for field in control.subviews.compactMap({ $0 as? NSTextField }).filter(\.isEditable) {
                    field.selectText(nil)
                    guard let editor = field.currentEditor() as? NSTextView, let container = editor.textContainer,
                          let manager = editor.layoutManager else { throw Failure(detail: "wide field editor") }
                    manager.ensureLayout(for: container)
                    let glyphs = manager.glyphRange(for: container)
                    let offset = editor.textContainerOrigin
                    let ink = manager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: offset.x, dy: offset.y)
                    let visible = editor.visibleRect.intersection(editor.convert(field.bounds, from: field))
                    let fits = window.firstResponder === editor && glyphs.length == 4 && !ink.isEmpty
                        && editor.selectedRange() == NSRange(location: 0, length: 4) && visible.contains(ink)
                    print("\(fits ? "PASS" : "FAIL") wide \(editor.string) glyphBounds=\(ink) visible=\(visible)")
                    if !fits { failures += 1 }
                    control.discardEditing()
                }
            }
        }
        return failures
    }

    private static func checkClipping(_ field: NSTextField, editor: NSTextView,
                                      in control: SelectionSizeControl, window: NSWindow) throws -> Int {
        guard let lock = control.subviews.compactMap({ $0 as? NSButton }).first,
              control.bounds.size == CGSize(width: 128, height: 25),
              lock.frame == CGRect(x: 41, y: 0, width: 22, height: 25) else {
            throw Failure(detail: "size bar or lock moved")
        }
        let lockAX = control.convert(window.convertFromScreen(lock.accessibilityFrame()), from: nil)
        guard lockAX.contains(lock.frame) else { throw Failure(detail: "missing lock accessibility frame") }
        let content = CGRect(x: field.frame.midX - 15, y: 4, width: 30, height: 17)
        func hit(_ x: CGFloat) -> NSView? {
            control.hitTest(control.convert(CGPoint(x: x, y: field.frame.midY), to: control.superview))
        }
        func snapshot(_ text: String, _ range: NSRange) throws -> NSBitmapImageRep {
            editor.string = text
            editor.setSelectedRange(range)
            editor.scrollRangeToVisible(range)
            control.layoutSubtreeIfNeeded()
            guard !window.isVisible, window.firstResponder === editor, editor.selectedRange() == range,
                  editor.string == text, let bitmap = control.bitmapImageRepForCachingDisplay(in: control.bounds) else {
                throw Failure(detail: "inactive or missing editor")
            }
            control.cacheDisplay(in: control.bounds, to: bitmap)
            return bitmap
        }

        var failures = 0
        for (text, reference) in [("12345678", "450"), (String(repeating: "9", count: 22), "abc")] {
            // Compare against a short draft with the same focus and validation border.
            let baseline = try snapshot(reference, NSRange(location: 3, length: 0))
            let count = text.utf16.count
            for selection in [NSRange(location: count, length: 0), NSRange(location: 0, length: count),
                              NSRange(location: 0, length: 0)] {
                let actual = try snapshot(text, selection)
                let scale = CGFloat(actual.pixelsWide) / control.bounds.width
                var leaks = 0, lockChanges = 0, inside = 0
                for y in 0..<actual.pixelsHigh {
                    for x in 0..<actual.pixelsWide {
                        let point = CGPoint(x: (CGFloat(x) + 0.5) / scale, y: (CGFloat(y) + 0.5) / scale)
                        guard actual.colorAt(x: x, y: y) != baseline.colorAt(x: x, y: y) else { continue }
                        if content.contains(point) { inside += 1 } else { leaks += 1 }
                        if lockAX.contains(point) { lockChanges += 1 }
                    }
                }
                let rect = editor.firstRect(forCharacterRange: selection, actualRange: nil)
                let caret = control.convert(window.convertFromScreen(rect), from: nil)
                let visible = caret.height > 0 && caret.minX >= content.minX && caret.maxX <= content.maxX
                    && caret.minY >= content.minY && caret.maxY <= content.maxY
                let hits = hit(lock.frame.minX + 1) === lock && hit(lock.frame.maxX - 1) === lock
                    && hit(content.minX + 2) === editor && hit(content.maxX - 2) === editor
                let passed = inside > 0 && leaks == 0 && lockChanges == 0 && visible && hits
                print("\(passed ? "PASS" : "FAIL") clip \(field.accessibilityIdentifier()) count=\(count) "
                      + "selection=\(selection) changed=\(inside) leaks=\(leaks) lock=\(lockChanges) caret=\(caret) hits=\(hits)")
                if !passed { failures += 1 }
            }
        }
        return failures
    }
}
