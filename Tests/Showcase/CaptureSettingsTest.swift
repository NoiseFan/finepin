import AppKit

/// Two separate processes share only a fresh test suite. No windows or event loop.
@main
@MainActor
struct CaptureSettingsTest {
    static func main() throws {
        let args = CommandLine.arguments
        let lang = args[2]
        let suite = "dev.finepin.test.settings.\(UUID(uuidString: args[3])!)"
        let defaults = UserDefaults(suiteName: suite)!
        let pin = PinPreferences(defaults)
        let scroll = ScrollPreferences(defaults)
        let menu = PinModeMenu(preferences: pin)
        let view = CaptureSettingsView(pinMenu: menu, scroll: scroll)
        view.appearance = NSAppearance(named: .aqua)
        view.layoutSubtreeIfNeeded()
        let card = view.subviews.compactMap { $0 as? NSBox }.first!
        let rows = card.contentView!
        let buttons = rows.subviews.compactMap { $0 as? NSPopUpButton }
        let labels = rows.subviews.compactMap { $0 as? NSTextField }
        let chinese = lang == "zh-Hans"
        let names = chinese ? ["置顶截图", "滚动截图"] : ["Pin screenshots", "Scrolling capture"]
        let pins = chinese ? ["静态", "动态"] : ["Static", "Live"]
        let modes = chinese ? ["手动滚动", "自动滚动"] : ["Manual scrolling", "Automatic scrolling"]
        let heading = chinese ? "截图" : "Capture"
        precondition(String(localized: "menu.settings", table: "CaptureSettings") == (chinese ? "设置…" : "Settings…"))
        precondition(String(localized: "settings.title", table: "CaptureSettings") == (chinese ? "设置" : "Settings"))
        precondition(card.accessibilityLabel() == heading)
        precondition(view.subviews.compactMap { ($0 as? NSTextField)?.stringValue } == [heading])
        precondition(labels.map(\.stringValue) == names && buttons.count == 2)
        let pinButton = buttons[0], scrollButton = buttons[1]
        precondition(pinButton.itemTitles == pins && scrollButton.itemTitles == modes)
        precondition(menu.item.submenu?.items.map(\.title) == pins)
        precondition(pinButton.frame.minY > scrollButton.frame.maxY)
        precondition(pinButton.frame.minX == scrollButton.frame.minX && pinButton.frame.size == scrollButton.frame.size)
        for (button, label) in zip(buttons, labels) {
            precondition(rows.bounds.contains(button.frame) && rows.bounds.contains(label.frame))
            precondition(!button.isHiddenOrHasHiddenAncestor && button.isEnabled)
            precondition(!button.pullsDown && button.accessibilityLabel() == label.stringValue)
            precondition(label.frame.maxX < button.frame.minX && label.frame.midY == button.frame.midY)
        }

        if args[4] == "fresh" {
            precondition(pin.mode == .still && scroll.mode == .manual)
            precondition(pinButton.title == pins[0] && scrollButton.title == modes[0])
            try render(view, buttons, to: URL(fileURLWithPath: args[1]).appendingPathComponent("\(lang)-manual.png"))
            choose(1, in: scrollButton)
            precondition(scroll.mode == .automatic && scrollButton.title == modes[1] && pin.mode == .still)
            choose(1, in: pinButton)
            let choices = menu.item.submenu!.items
            precondition(pin.mode == .live && choices.map(\.state) == [.off, .on])
            send(choices[0].action, to: choices[0].target, from: choices[0])
            precondition(pin.mode == .still && choices.map(\.state) == [.on, .off] && pinButton.title == pins[0])
            precondition(scroll.mode == .automatic && scrollButton.title == modes[1])
        } else {
            defer { defaults.removePersistentDomain(forName: suite) }
            precondition(scroll.mode == .automatic && scrollButton.title == modes[1])
            precondition(pinButton.title == pins[0])
            try render(view, buttons, to: URL(fileURLWithPath: args[1]).appendingPathComponent("\(lang)-automatic.png"))
            var session = ScrollPolicy(heightInPoints: 200, mode: scroll.mode)
            precondition(session.target == nil && session.acceptFirstFrame(at: .zero))
            precondition(session.target != nil)
            session.toggle(at: .seconds(1))
            session.cancel()
            view.reload()
            precondition(session.mode == .manual && scroll.mode == .automatic && scrollButton.title == modes[1])
            var next = ScrollPolicy(heightInPoints: 200, mode: scroll.mode)
            precondition(next.acceptFirstFrame(at: .zero) && next.target != nil)
            choose(0, in: scrollButton)
            precondition(next.mode == .automatic && scroll.mode == .manual && scrollButton.title == modes[0])
            var manual = ScrollPolicy(heightInPoints: 200, mode: scroll.mode)
            precondition(manual.acceptFirstFrame(at: .zero) && manual.target == nil)
        }
        print("PASS capture settings \(lang) \(args[4])")
    }

    static func choose(_ index: Int, in button: NSPopUpButton) {
        button.selectItem(at: index)
        send(button.action, to: button.target, from: button)
    }

    // Deliver the actual wired selector directly, without application event dispatch.
    static func send(_ action: Selector?, to target: AnyObject?, from sender: AnyObject) {
        _ = (target as! NSObject).perform(action!, with: sender)
    }

    static func render(_ view: CaptureSettingsView, _ buttons: [NSPopUpButton], to url: URL) throws {
        precondition(view.window == nil && view.superview == nil)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 2,
                                      pixelsHigh: Int(view.bounds.height) * 2, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                      bitsPerPixel: 0)!
        bitmap.size = view.bounds.size
        let frames = buttons.map { view.convert($0.bounds, from: $0) }
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            let context = NSGraphicsContext(bitmapImageRep: bitmap)!
            NSGraphicsContext.current = context
            NSColor.windowBackgroundColor.setFill()
            view.bounds.fill()
            // Detached popups can omit their native cells during recursive display.
            // Paint each cell exactly once in its own flipped coordinate system.
            buttons.forEach { $0.isHidden = true }
            view.displayIgnoringOpacity(view.bounds, in: context)
            for (button, frame) in zip(buttons, frames) {
                button.isHidden = false
                context.cgContext.saveGState()
                context.cgContext.translateBy(x: frame.minX, y: frame.maxY)
                context.cgContext.scaleBy(x: 1, y: -1)
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context.cgContext, flipped: true)
                button.cell?.draw(withFrame: button.bounds, in: button)
                context.cgContext.restoreGState()
            }
        }
        for frame in frames {
            // Require dark text in the leading half, excluding the arrow and bezel.
            let start = Int(frame.minX * 2) + 16
            let top = Int((view.bounds.height - frame.maxY) * 2) + 10
            var ink = 0
            for y in top..<(top + 32) {
                for x in start..<Int(frame.midX * 2) where bitmap.colorAt(x: x, y: y)!.brightnessComponent < 0.5 {
                    ink += 1
                }
            }
            precondition(ink > 50, "Missing popup title in offscreen output")
        }
        guard let data = bitmap.representation(using: .png, properties: [:]),
              let png = ScreenshotFile.rasterOnlyPNG(data) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url, options: .atomic)
    }
}
