import AppKit
import ImageIO

/// Exercises only unattached Finepin controls. The entire input is drawn below.
@main
@MainActor
struct ScrollPreviewAlbum {
    static let canvas = CGRect(x: 0, y: 0, width: 840, height: 460)
    static let center = CGRect(x: 104, y: 88, width: 520, height: 320)

    static func main() throws {
        let chinese = CommandLine.arguments.last == "(zh-Hans)"
        var actions: [ShotToolbarAction] = []
        let preview = ScrollPreviewView { actions.append($0) }
        preview.frame = canvas
        let buttons = preview.toolbar.subviews.compactMap { $0 as? NSButton }
        precondition(buttons.map { $0.accessibilityIdentifier() } == [
            "cancel", "output.editor", "scroll", "output.save", "output.copy"
        ])
        precondition(buttons[3].accessibilityLabel() == (chinese ? "保存" : "Save"))
        let notice = preview.subviews.first { $0 !== preview.toolbar }!
        let label = notice.subviews.compactMap { $0 as? NSTextField }.first!
        let source = page(rows: 12)
        preview.update(state: .preparing, selection: center, visibleBounds: canvas)
        precondition(label.stringValue == (chinese ? "准备中" : "Preparing"))
        precondition(preview.image == nil && preview.previewFrame.isEmpty)
        precondition(preview.toolbar.frame.maxX == center.maxX && preview.toolbar.frame.maxY == center.minY - 8)
        precondition(buttons.map(\.isEnabled) == [true, false, false, false, false])
        buttons.forEach { $0.performClick(nil) }
        precondition(actions == [.cancel])
        actions.removeAll()
        preview.update(state: .manual, acceptedImage: source, selection: center, visibleBounds: canvas)
        let lastFrame = preview.previewFrame
        precondition(!lastFrame.isEmpty && preview.hitTest(CGPoint(x: lastFrame.midX, y: lastFrame.midY)) == nil)
        precondition(notice.isHidden && buttons.allSatisfy(\.isEnabled))
        precondition(buttons[2].toolTip == (chinese ? "开始自动滚动（空格）" : "Start automatic scrolling (Space)"))
        preview.toolbar.layout()
        for button in buttons {
            precondition(button.image?.isTemplate == true && preview.toolbar.bounds.contains(button.frame))
            let p = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: preview)
            precondition(preview.hitTest(p) === button)
            button.performClick(nil)
        }
        precondition(actions == [.cancel, .output(.editor), .scroll, .output(.save), .output(.copy)])
        for state in ScrollPreviewState.allCases where state != .preparing {
            preview.update(state: state, selection: center, visibleBounds: canvas)
            precondition(preview.image === source && preview.previewFrame == lastFrame)
            precondition(buttons[2].contentTintColor == .controlAccentColor)
            precondition(buttons[2].accessibilityValue() as? String == String(localized: "toolbar.selected"))
            let expected = state.toolbarState(hasImage: true)
            precondition(buttons.map(\.isEnabled) == [true, expected.canOutput, expected.canScroll,
                                                     expected.canOutput, expected.canOutput])
            if state == .automatic {
                precondition(buttons[2].toolTip == (chinese ? "切回手动滚动（空格）" : "Switch to manual scrolling (Space)"))
            } else if !expected.canScroll {
                precondition(buttons[2].toolTip == String(localized: "toolbar.scroll"))
            }
            precondition(notice.isHidden == (state == .manual))
            if !notice.isHidden {
                precondition(abs(label.frame.midY - notice.bounds.midY) < 0.001)
                precondition(!label.stringValue.isEmpty && !label.stringValue.hasPrefix("scroll."))
                precondition(canvas.contains(notice.frame) && !notice.frame.intersects(preview.toolbar.frame))
            }
        }
        let appended = page(rows: 18)
        preview.update(state: .manual, acceptedImage: appended, selection: center, visibleBounds: canvas)
        precondition(preview.image === appended && preview.previewFrame.height > lastFrame.height)
        precondition(notice.isHidden && buttons.allSatisfy(\.isEnabled))
        preview.update(state: .preparing, selection: center, visibleBounds: canvas)
        precondition(preview.image == nil && preview.previewFrame.isEmpty)
        let region = ShotToolbar(contents: .regionActions) { _ in }
        let regionIDs = region.subviews.compactMap { ($0 as? NSButton)?.accessibilityIdentifier() }
        precondition(regionIDs.suffix(4) == ["output.editor", "output.save", "output.saveAs", "output.copy"])
        precondition(!regionIDs.contains("scroll"))
        let full = ShotToolbar(contents: .all(allowsScrolling: true)) { _ in }
        let primary = full.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == "scroll" }!
        precondition(primary.contentTintColor != .controlAccentColor && primary.toolTip == String(localized: "toolbar.scroll"))
        print("SCROLL_PREVIEW_CONTROLS_PASS \(chinese ? "zh-Hans" : "en")")
        if chinese { return }

        try example("preparing", .preparing, center, rows: 4)
        try example("automatic", .automatic, center, rows: 12)
        try example("paused", .paused, center.offsetBy(dx: 180, dy: 0), rows: 22)
        try example("limit", .imageLimit, CGRect(x: 30, y: 88, width: 780, height: 320), rows: 40)
    }

    static func bitmap(_ size: CGSize) -> CGContext {
        let c = CGContext(data: nil, width: Int(size.width) * 2, height: Int(size.height) * 2,
                          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: 2, y: 2)
        return c
    }

    static func page(rows: Int, width: CGFloat = 520) -> CGImage {
        let c = bitmap(CGSize(width: width, height: CGFloat(rows * 80)))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }
        let colors: [NSColor] = [.systemTeal, .systemIndigo, .systemOrange, .systemBlue, .systemPurple]
        for i in 0..<rows {
            let y = CGFloat((rows - i - 1) * 80)
            c.setFillColor(gray: i.isMultiple(of: 2) ? 1 : 0.97, alpha: 1)
            c.fill(CGRect(x: 0, y: y, width: width, height: 80))
            let color = colors[i % colors.count]
            color.setFill()
            NSBezierPath(roundedRect: CGRect(x: 22, y: y + 16, width: 48, height: 48), xRadius: 12, yRadius: 12).fill()
            let n = String(format: "%02d", i + 1) as NSString
            n.draw(at: CGPoint(x: 33, y: y + 29), withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 19, weight: .bold), .foregroundColor: NSColor.white
            ])
            for j in 0..<2 {
                c.setFillColor(gray: j == 0 ? 0.23 : 0.76, alpha: 1)
                let w = CGFloat(90 + (i * 43) % 108 + j * 86)
                let bar = CGRect(x: 92, y: y + 46 - CGFloat(j * 19), width: w, height: 9)
                c.addPath(CGPath(roundedRect: bar, cornerWidth: 4, cornerHeight: 4, transform: nil))
                c.fillPath()
            }
        }
        return c.makeImage()!
    }

    static func paint(_ view: NSView, at origin: CGPoint, in c: CGContext) {
        precondition(view.window == nil)
        view.layoutSubtreeIfNeeded()
        NSGraphicsContext.saveGraphicsState()
        c.saveGState()
        c.translateBy(x: origin.x, y: origin.y)
        if view.isFlipped {
            c.translateBy(x: 0, y: view.bounds.height)
            c.scaleBy(x: 1, y: -1)
        }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: view.isFlipped)
        if let layer = view.layer, layer.backgroundColor != nil { layer.render(in: c) }
        view.draw(view.bounds)
        c.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
        for child in view.subviews where !child.isHidden && !child.frame.isEmpty {
            let y = view.isFlipped ? view.bounds.height - child.frame.maxY : child.frame.minY
            paint(child, at: CGPoint(x: origin.x + child.frame.minX, y: origin.y + y), in: c)
        }
    }

    static func example(_ name: String, _ state: ScrollPreviewState, _ selection: CGRect, rows: Int) throws {
        let c = bitmap(canvas.size)
        c.setFillColor(red: 0.32, green: 0.37, blue: 0.46, alpha: 1)
        c.fill(canvas)
        let source = page(rows: rows, width: selection.width)
        let pixels = CGRect(x: 0, y: source.height - 640, width: source.width, height: 640)
        c.draw(source.cropping(to: pixels)!, in: selection)
        let preview = ScrollPreviewView { _ in }
        preview.frame = canvas
        preview.update(state: state, acceptedImage: state == .preparing ? nil : source,
                       selection: selection, visibleBounds: canvas)
        preview.toolbar.layout()
        paint(preview, at: .zero, in: c)
        let data = NSMutableData()
        let file = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(file, c.makeImage()!, nil)
        guard CGImageDestinationFinalize(file), let png = ScreenshotFile.rasterOnlyPNG(data as Data) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
        try png.write(to: output, options: .atomic)
    }
}
