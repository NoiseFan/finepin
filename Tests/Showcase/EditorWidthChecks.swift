import AppKit

@MainActor
final class SelectionOverlayView: NSView {
    func drawSelectionHandles(in rect: CGRect) {}
}

@main @MainActor
struct EditorWidthChecks {
    struct DisabledBoard {
        enum Kind { case string }
        func string(forType: Kind) -> String? { nil }
        func clearContents() {}
        func setString(_ string: String, forType: Kind) -> Bool { false }
    }
    static let board = DisabledBoard()
    static var available = CGRect.zero
    static var unexpectedOutput = false
    struct Failure: Error {
        let line: Int
        var detail = ""
    }

    static func check(_ ok: Bool, _ detail: String = "", line: Int = #line) throws {
        guard ok else { throw Failure(line: line, detail: detail) }
    }

    static func main() {
        do { try run() }
        catch { print("FAIL editor width", error); exit(1) }
    }

    static func render(_ content: NSView) throws -> NSBitmapImageRep {
        let size = content.bounds.size
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(2 * size.width), pixelsHigh: Int(2 * size.height),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32)
        else { throw Failure(line: #line) }
        bitmap.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw Failure(line: #line) }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        content.displayIgnoringOpacity(content.bounds, in: context)
        return bitmap
    }

    static func hasInk(in frame: CGRect, bitmap: NSBitmapImageRep, blueCopy: Bool = false) -> Bool {
        let area = frame.insetBy(dx: 2, dy: 2)
        let rows = Int(2 * area.minY)..<Int(2 * area.maxY)
        let columns = Int(2 * area.minX)..<Int(2 * area.maxX)
        guard !rows.isEmpty && !columns.isEmpty, rows.lowerBound >= 0, rows.upperBound <= bitmap.pixelsHigh,
              columns.lowerBound >= 0, columns.upperBound <= bitmap.pixelsWide else { return false }
        var darkest: CGFloat = 1, brightest: CGFloat = 0
        var blue = 0, white = 0
        for y in rows {
            for x in columns {
                if let pixel = bitmap.colorAt(x: x, y: bitmap.pixelsHigh - y - 1)?.usingColorSpace(.sRGB) {
                    darkest = min(darkest, pixel.brightnessComponent)
                    brightest = max(brightest, pixel.brightnessComponent)
                    if blueCopy && pixel.alphaComponent > 0.95 && pixel.blueComponent > 0.9 {
                        if pixel.redComponent < 0.1 && (0.3...0.55).contains(pixel.greenComponent) { blue += 1 }
                        if pixel.redComponent > 0.9 && pixel.greenComponent > 0.9 { white += 1 }
                    }
                }
            }
        }
        // White copy text and the blue surface both have maximum HSV brightness.
        if blueCopy { return blue > 100 && white > 12 }
        return brightest - darkest > 0.12
    }

    static func verifyReadouts(_ panel: ShapeStyleControls, toolbar: ShotToolbar,
                               canvas: EditorCanvas, content: NSView) throws {
        let chinese = CommandLine.arguments.last == "(zh-Hans)"
        for tool in ["mosaic", "text"] {
            let text = tool == "text"
            let title = text ? (chinese ? "字号" : "Font size") : (chinese ? "像素块大小" : "Pixel block size")
            let initial = text ? 24 : 16
            guard let button = toolbar.subviews.first(where: { $0.accessibilityIdentifier() == "tool." + tool }) as? NSButton
            else { throw Failure(line: #line, detail: tool) }
            button.performClick(nil)
            content.layoutSubtreeIfNeeded()
            guard let slider = panel.subviews.compactMap({ $0 as? NSSlider }).first,
                  let action = slider.action else { throw Failure(line: #line, detail: tool) }
            let track = slider.frame
            func verify(_ value: Int, _ phase: String) throws {
                content.layoutSubtreeIfNeeded()
                let expected = "\(value) " + (text ? "pt" : "px")
                let detail = "\(phase) \(title) \(expected) width=\(content.bounds.width)"
                let labels = panel.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
                guard labels.count == 2, let name = labels.first(where: { $0.stringValue == title }),
                      let reading = labels.first(where: { $0.stringValue == expected }) else {
                    throw Failure(line: #line, detail: detail + " observed=\(labels.map(\.stringValue))")
                }
                try check(!panel.isHidden && !slider.isHidden && slider.frame == track && track.width >= 56, detail)
                try check(name.frame.maxX < track.minX && track.maxX < reading.frame.minX, detail)
                try check(canvas.currentStyle.width == value && slider.doubleValue == Double(value), detail)
                let colors = panel.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
                try check(colors.count == (text ? 8 : 0) && colors.allSatisfy { $0.frame.maxX < name.frame.minX }, detail)
                try autoreleasepool {
                    let bitmap = try render(content)
                    for label in labels {
                        let frame = content.convert(label.bounds, from: label)
                        try check(content.bounds.contains(frame) && panel.bounds.contains(label.frame), detail)
                        try check(label.intrinsicContentSize.width <= label.frame.width && hasInk(in: frame, bitmap: bitmap), detail)
                    }
                }
                let frame = content.convert(slider.bounds, from: slider)
                try check(content.hitTest(CGPoint(x: frame.midX, y: frame.midY)) === slider, detail)
            }
            try verify(initial, "initial")
            for value in text ? [8, 144, initial] : [4, 64, initial] {
                panel.trackEditorSlider(true)
                slider.doubleValue = Double(value)
                try check(slider.sendAction(action, to: slider.target))
                try verify(value, "tracking")
                panel.trackEditorSlider(false)
                try verify(value, "released")
            }
        }
    }

    static func run() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard let raw = CommandLine.arguments.dropFirst().first,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 180, height: 110, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage() else { throw Failure(line: #line) }
        let directory = URL(fileURLWithPath: raw)
        for width: CGFloat in [420, 449, 450, 500, 548, 620, 821, 822, 960, 1000] {
            available = CGRect(x: 0, y: 0, width: width, height: 720)
            for pin in [false, true] {
                let source = try EditorSource(sessionID: UUID(), image: image, surface: pin ? .pin : .quickActions)
                let editor = ScreenshotEditor(source: source, directory: directory, clipboard: board, screen: nil,
                                              repin: { _ in unexpectedOutput = true; return false })
                defer { editor.discard() }
                editor.canvas.document = EditorDocument(crop: image)
                editor.canvas.onChange?()
                let window = editor.window
                guard let content = window.contentView else { throw Failure(line: #line) }
                func verify(_ stage: String) throws {
                    content.layoutSubtreeIfNeeded()
                    let bars = content.subviews.compactMap { $0 as? ShotToolbar }
                    guard let toolbar = bars.first, let panel = content.subviews.compactMap({ $0 as? ShapeStyleControls }).first
                    else { throw Failure(line: #line) }
                    let label = "\(stage) pin=\(pin) available=\(width) window=\(window.frame.width)"
                        + " content=\(content.bounds.width) toolbar=\(toolbar.frame) bounds=\(toolbar.bounds)"
                    print("VERIFY", label)
                    try check(!window.isVisible && window.frame.width <= width + 0.01, label)
                    try check(content.bounds.width <= window.frame.width + 0.01, label)
                    try check(bars.count == (pin ? 2 : 3))
                    if !pin {
                        let expected = ScreenshotEditorLayout(size: content.bounds.size)
                        try check(bars.map(\.frame) == [expected.toolbar, expected.history, expected.footer], label)
                        try check(panel.frame == expected.styles && editor.canvas.frame == expected.canvas, label)
                        try check(window.title.hasSuffix("180 × 110 px"))
                        try check(window.standardWindowButton(.closeButton)?.accessibilityIdentifier() == "cancel")
                        let ids = bars.map { $0.subviews.compactMap { ($0 as? NSButton)?.accessibilityIdentifier() } }
                        try check(ids[0] == ScreenshotEditorLayout.tools.map { "tool." + $0.rawValue })
                        try check(ids[1] == ["undo", "redo"])
                        try check(ids[2] == ["output.saveAs", "output.save", "output.copy"])
                        let footer = bars[2].subviews.compactMap { $0 as? NSButton }
                        let titles = [String(localized: "editor.saveAs"), String(localized: "editor.save"),
                                      String(localized: "toolbar.copy")]
                        try check(footer.map(\.title) == titles && footer.allSatisfy { $0.isEnabled })
                        try check(footer.map { $0.frame.width } == [72, 112, 56])
                    }
                    let bitmap = try render(content)
                    if !pin {
                        // Inspect the composed window, including any paint from later siblings.
                        guard let title = content.subviews.compactMap({ $0 as? NSTextField }).first else {
                            throw Failure(line: #line, detail: "missing editor title")
                        }
                        try check(title.stringValue == window.title && hasInk(in: title.frame, bitmap: bitmap),
                                  "occluded title " + label)
                        for control in panel.subviews where !control.isHidden {
                            let frame = content.convert(control.bounds, from: control)
                            let detail = "occluded style \(control.accessibilityIdentifier()) " + label
                            if let swatch = control as? NSButton {
                                let x = Int(2 * frame.midX), y = bitmap.pixelsHigh - Int(2 * frame.midY) - 1
                                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                                    throw Failure(line: #line, detail: detail)
                                }
                                let actual = [color.redComponent, color.greenComponent, color.blueComponent]
                                let expected = [swatch.tag >> 16, (swatch.tag >> 8) & 255, swatch.tag & 255]
                                try check(color.alphaComponent > 0.95 && zip(actual, expected).allSatisfy {
                                    abs($0 * 255 - CGFloat($1)) <= 4
                                }, detail + " rgb=\(actual)")
                            } else {
                                try check(hasInk(in: frame, bitmap: bitmap), detail)
                            }
                        }
                    }
                    for bar in bars {
                        try check(content.bounds.contains(bar.frame), label)
                        let buttons = bar.subviews.compactMap { $0 as? NSButton }
                        try check(!buttons.isEmpty)
                        for button in buttons {
                            let id = button.accessibilityIdentifier()
                            let frame = content.convert(button.bounds, from: button)
                            try check(!button.isHidden && frame.width > 12 && frame.height > 12, id)
                            try check(content.bounds.contains(frame), id)
                            if !pin && bar !== bars.last {
                                try check(frame.size == CGSize(width: 32, height: 32), id)
                                try check(button.image?.size == CGSize(width: 24, height: 24), id)
                            }
                            if !pin || button === buttons.first || button === buttons.last || id == "output.saveAs" || id == "tool.number" {
                                try check(hasInk(in: frame, bitmap: bitmap, blueCopy: !pin && id == "output.copy"), id)
                            }
                            for x in [frame.minX + 1, frame.midX, frame.maxX - 1] {
                                try check(content.hitTest(CGPoint(x: x, y: frame.midY)) === button, id)
                            }
                        }
                    }
                    for id in ["pen", "highlighter", "number"] {
                        guard let button = toolbar.subviews.first(where: { $0.accessibilityIdentifier() == "tool." + id }) as? NSButton
                        else { throw Failure(line: #line) }
                        button.performClick(nil)
                        content.layoutSubtreeIfNeeded()
                        try check(editor.canvas.selectedTool?.rawValue == id && !panel.isHidden)
                        try check(content.bounds.contains(panel.frame) && !panel.frame.intersects(toolbar.frame))
                        guard let slider = panel.subviews.compactMap({ $0 as? NSSlider }).first,
                              let action = slider.action else { throw Failure(line: #line) }
                        if id == "number" {
                            try check(slider.isHidden)
                            if pin { try check(panel.frame.width == 188) }
                            else { try check(panel.frame == ScreenshotEditorLayout(size: content.bounds.size).styles) }
                            let swatches = panel.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
                            try check(swatches.count == 8)
                            for swatch in swatches {
                                try check(swatch.sendAction(swatch.action, to: swatch.target))
                                try check(editor.canvas.currentStyle.rgb == swatch.tag)
                            }
                        } else {
                            try check(!slider.isHidden)
                            for limit in [9999, id == "pen" ? 1 : 5] {
                                slider.doubleValue = limit == 9999 ? slider.maxValue : slider.minValue
                                try check(slider.sendAction(action, to: slider.target))
                                try check(editor.canvas.currentStyle.width == limit)
                            }
                        }
                        for view in panel.subviews where !view.isHidden && (view is NSButton || view is NSSlider) {
                            let frame = content.convert(view.bounds, from: view)
                            try check(content.bounds.contains(frame))
                            try check(content.hitTest(CGPoint(x: frame.midX, y: frame.midY)) === view, view.accessibilityIdentifier())
                        }
                    }
                    if !pin {
                        try verifyReadouts(panel, toolbar: toolbar, canvas: editor.canvas, content: content)
                    }
                }
                try verify("open")
                window.setContentSize(CGSize(width: width, height: 500))
                try verify("expand")
                if !pin {
                    try check(content.bounds.size == CGSize(width: width, height: 500), "actual expanded size")
                    if width == 1000 {
                        let reference = CGSize(width: 1000, height: 750)
                        window.setContentSize(reference)
                        try verify("reference")
                        try check(content.bounds.size == reference, "actual reference size")
                    }
                }
                window.setContentSize(CGSize(width: 420, height: 420))
                try verify("shrink")
                try check(!unexpectedOutput)
            }
        }
        print("PASS hidden editor and pin editor layout, toolbar edges, color and width controls", CommandLine.arguments.last ?? "")
    }
}
