import AppKit

/// Two separate processes share only a fresh test suite. No windows or event loop.
@main
@MainActor
struct CaptureSettingsTest {
    struct Failure: Error {
        let line: Int
        var reason = "Unexpected control state"
    }

    static func check(_ condition: Bool, _ message: String = "Unexpected control state", line: Int = #line) throws {
        guard condition else { throw Failure(line: line, reason: message) }
    }

    static func main() {
        do { try verify() } catch {
            print("FAIL CaptureSettingsTest.swift \(error)")
            exit(1)
        }
    }

    static func verify() throws {
        let args = CommandLine.arguments
        guard args.count >= 5, let id = UUID(uuidString: args[3]) else { throw Failure(line: #line) }
        let lang = args[2]
        let suite = "dev.finepin.test.settings.\(id)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure(line: #line) }
        var preserveForReopen = false
        defer { if !preserveForReopen { defaults.removePersistentDomain(forName: suite) } }
        let pin = PinPreferences(defaults)
        let scroll = ScrollPreferences(defaults)
        let menu = PinModeMenu(preferences: pin)
        let destination = CaptureDestinationPreferences(defaults)
        let view = CaptureSettingsView(pinMenu: menu, scroll: scroll, styles: CaptureStylePreferences(defaults),
                                       destination: destination)
        view.appearance = NSAppearance(named: .aqua)
        view.layoutSubtreeIfNeeded()
        let cards = view.subviews.compactMap { $0 as? NSBox }
        guard let card = cards.first, let rows = card.contentView,
              let styles = cards.last?.contentView else { throw Failure(line: #line) }
        let buttons = rows.subviews.compactMap { $0 as? NSPopUpButton }
        let labels = rows.subviews.compactMap { $0 as? NSTextField }
        let chinese = lang == "zh-Hans"
        let names = chinese ? ["截图后", "置顶截图", "滚动截图"] : ["After capture", "Pin screenshots", "Scrolling capture"]
        let modesAfter = chinese ? ["快捷操作", "打开编辑器"] : ["Quick Actions", "Open in Editor"]
        let actions = rows.subviews.compactMap { $0 as? NSButton }.filter { !($0 is NSPopUpButton) }
        let titles = chinese ? ["区域截图", "窗口截图", "全屏截图"] : ["Capture Region", "Capture Window", "Capture Full Screen"]
        try check(actions.map(\.title) == titles)
        var selections = [ManualCapture]()
        view.onCapture = { selections.append($0) }
        for action in actions {
            try check(action.isEnabled && rows.bounds.contains(action.frame))
            try check(action.intrinsicContentSize.width <= action.frame.width, "clipped \(action.title) \(action.intrinsicContentSize)")
            try send(action.action, to: action.target, from: action)
        }
        try check(selections == ManualCapture.allCases)
        let pins = chinese ? ["静态", "动态"] : ["Static", "Live"]
        let modes = chinese ? ["手动滚动", "自动滚动"] : ["Manual scrolling", "Automatic scrolling"]
        let heading = chinese ? "截图" : "Capture"
        try check(String(localized: "menu.settings", table: "CaptureSettings") == (chinese ? "设置…" : "Settings…"))
        try check(String(localized: "settings.title", table: "CaptureSettings") == (chinese ? "设置" : "Settings"))
        try check(card.accessibilityLabel() == heading)
        try check(view.subviews.compactMap { ($0 as? NSTextField)?.stringValue } == [heading, chinese ? "默认样式" : "Default styles"])
        try check(labels.map(\.stringValue) == names && buttons.count == 3)
        let after = buttons[0], pinButton = buttons[1], scrollButton = buttons[2]
        try check(after.itemTitles == modesAfter && after.frame.minY > pinButton.frame.maxY)
        try check(pinButton.itemTitles == pins && scrollButton.itemTitles == modes)
        try check(menu.item.submenu?.items.map(\.title) == pins)
        try check(pinButton.frame.minY > scrollButton.frame.maxY)
        try check(pinButton.frame.minX == scrollButton.frame.minX && pinButton.frame.size == scrollButton.frame.size)
        for (button, label) in zip(buttons, labels) {
            try check(rows.bounds.contains(button.frame) && rows.bounds.contains(label.frame))
            try check(!button.isHiddenOrHasHiddenAncestor && button.isEnabled)
            try check(!button.pullsDown && button.accessibilityLabel() == label.stringValue)
            try check(label.frame.maxX < button.frame.minX && label.frame.midY == button.frame.midY)
        }

        let preferences = CaptureStylePreferences(defaults)
        let styleRows = styles.subviews.filter {
            $0.subviews.contains { $0 is NumberInput }
        }
        let fields = styleRows.compactMap { $0.subviews.compactMap { $0 as? NumberInput }.first }
        let palettes = styleRows.map { $0.subviews.flatMap { $0.subviews.compactMap { $0 as? NSButton } } }
        func chosen(_ button: NSButton) -> Bool {
            button.accessibilityValue() as? String == String(localized: "toolbar.selected")
        }
        try check(palettes.map(\.count) == [8, 8, 8, 8, 8, 8, 8, 0, 8] && fields.count == 9)
        for row in palettes where !row.isEmpty {
            try check(row.map(\.tag) == ShapeStyle.palette && row.filter(chosen).count == 1)
            try check(row.allSatisfy { $0.toolTip != nil && $0.bounds.size == NSSize(width: 20, height: 20) })
        }
        try check(ShapeStyle.palette.count == 8)
        for index in ShapeStyle.palette.indices {
            let x = palettes.filter { !$0.isEmpty }.map { view.convert($0[index].bounds, from: $0[index]).midX }
            try check(Set(x).count == 1)
        }

        try check(fields[1].accessibilityIdentifier() == "settings.circle.width")
        try check(fields[1].accessibilityLabel() == (chinese ? "椭圆 · 线宽" : "Ellipse · Stroke width"))
        try check(styleRows[1].subviews.compactMap { $0 as? NSImageView }.first?.image?.isTemplate == true)
        try check(fields[2].accessibilityIdentifier() == "settings.line.width")
        try check(fields[2].accessibilityLabel() == (chinese ? "直线 · 线宽" : "Line · Stroke width"))
        try check(fields[3].accessibilityIdentifier() == "settings.arrow.width")
        try check(styleRows[2].frame.minY == styleRows[3].frame.maxY)
        try check(styleRows[2].subviews.compactMap { $0 as? NSImageView }.first?.image?.isTemplate == true)
        try check(styleRows[2].subviews.compactMap { ($0 as? NSTextField)?.stringValue }.contains("px"))
        try check(fields[4].accessibilityIdentifier() == "settings.pen.width")
        try check(fields[5].accessibilityIdentifier() == "settings.highlighter.width")
        try check(fields[4].accessibilityLabel() == (chinese ? "画笔 · 线宽" : "Pen · Stroke width"))
        try check(fields[5].accessibilityLabel() == (chinese ? "荧光笔 · 线宽" : "Highlighter · Stroke width"))
        for i in [4, 5] {
            try check(styleRows[i].subviews.compactMap { $0 as? NSImageView }.first?.image?.isTemplate == true)
            guard let name = styleRows[i].subviews.compactMap({ $0 as? NSTextField }).first,
                  let palette = palettes[i].first?.superview else { throw Failure(line: #line) }
            try check(name.frame.maxX <= palette.frame.minX && name.intrinsicContentSize.width <= name.frame.width)
        }
        try check(fields[6].accessibilityIdentifier() == "settings.text.width")
        try check(fields[6].accessibilityLabel() == (chinese ? "字号" : "Font size"))
        try check(fields[7].accessibilityIdentifier() == "settings.mosaic.width")
        try check(fields[8].accessibilityIdentifier() == "settings.regionHighlight.width")
        try check(fields[8].accessibilityLabel() == (chinese ? "高亮选区 · 线宽" : "Region highlight · Stroke width"))
        let name = chinese ? "高亮选区" : "Region highlight"
        guard let title = styleRows[8].subviews.compactMap({ $0 as? NSTextField }).first(where: { $0.stringValue == name }),
              let palette = palettes[8].first?.superview else { throw Failure(line: #line) }
        try check(title.frame.maxX <= palette.frame.minX && title.intrinsicContentSize.width <= title.frame.width,
                  "clipped highlight label \(title.intrinsicContentSize) \(title.frame)")
        try check(styleRows[6].frame.minY > styleRows[7].frame.minY)
        try check(styleRows[6].subviews.compactMap { $0 as? NSImageView }.first?.image?.isTemplate == true)
        let labelsForText = styleRows[6].subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        try check(labelsForText.contains("pt") && !labelsForText.contains(chinese ? "字号" : "Font size"))

        if args[4] == "fresh" {
            try check(fields.map(\.stringValue) == ["4", "4", "4", "4", "4", "20", "24", "16", "0"])
            for (i, row) in palettes.enumerated() where !row.isEmpty {
                try check(chosen(row[i == 5 ? 2 : 0]))
            }
            try check(pin.mode == .still && scroll.mode == .manual)
            try check(pinButton.title == pins[0] && scrollButton.title == modes[0])
            try render(view, buttons + actions, to: URL(fileURLWithPath: args[1]).appendingPathComponent("\(lang)-manual.png"))
            for row in palettes where !row.isEmpty {
                for button in row {
                    try send(button.action, to: button.target, from: button)
                    try check(chosen(button) && row.filter(chosen).count == 1)
                }
            }
            for (row, index) in [(0, 3), (1, 2), (2, 4), (3, 1), (4, 6), (5, 3), (6, 5), (8, 4)] {
                let button = palettes[row][index]
                try send(button.action, to: button.target, from: button)
            }
            preferences.setWidth(27, for: .rectangle)
            preferences.setWidth(12, for: .circle)
            preferences.setWidth(8, for: .line)
            preferences.setWidth(9, for: .arrow)
            preferences.setWidth(1, for: .pen)
            preferences.setWidth(5, for: .highlighter)
            preferences.setWidth(30, for: .text)
            preferences.setWidth(32, for: .mosaic)
            preferences.setWidth(6, for: .regionHighlight)
            view.reload()
            try check(fields.map(\.stringValue) == ["27", "12", "8", "9", "1", "5", "30", "32", "6"])
            try check(after.title == modesAfter[0] && destination.destination == .quickActions)
            try choose(1, in: after)
            try check(destination.destination == .editor)
            try choose(1, in: scrollButton)
            try check(scroll.mode == .automatic && scrollButton.title == modes[1] && pin.mode == .still)
            try choose(1, in: pinButton)
            guard let choices = menu.item.submenu?.items else { throw Failure(line: #line) }
            try check(pin.mode == .live && choices.map(\.state) == [.off, .on])
            try send(choices[0].action, to: choices[0].target, from: choices[0])
            try check(pin.mode == .still && choices.map(\.state) == [.on, .off] && pinButton.title == pins[0])
            try check(scroll.mode == .automatic && scrollButton.title == modes[1])
            preserveForReopen = true
        } else {
            try check(fields.map(\.stringValue) == ["27", "12", "8", "9", "1", "5", "30", "32", "6"])
            try check(chosen(palettes[0][3]) && chosen(palettes[2][4]) && chosen(palettes[3][1]) && chosen(palettes[6][5]))
            try check(after.title == modesAfter[1] && destination.destination == .editor)
            var nextCapture = preferences.snapshot()
            try check(nextCapture.style == ShapeStyle(rgb: ShapeStyle.palette[3], width: 27))
            nextCapture.tool = .ellipse
            try check(nextCapture.style == ShapeStyle(rgb: ShapeStyle.palette[2], width: 12) && chosen(palettes[1][2]))
            nextCapture.tool = .line
            try check(nextCapture.style == ShapeStyle(rgb: ShapeStyle.palette[4], width: 8))
            nextCapture.tool = .arrow
            try check(nextCapture.style == ShapeStyle(rgb: ShapeStyle.palette[1], width: 9))
            nextCapture.tool = .pen
            try check(nextCapture.style == ShapeStyle(rgb: ShapeStyle.palette[6], width: 1) && chosen(palettes[4][6]))
            nextCapture.tool = .highlighter
            try check(nextCapture.style == ShapeStyle(rgb: ShapeStyle.palette[3], width: 5) && chosen(palettes[5][3]))
            nextCapture.tool = .text
            try check(nextCapture.style == ShapeStyle(rgb: ShapeStyle.palette[5], width: 30))
            nextCapture.tool = .mosaic
            try check(nextCapture.style.width == 32)
            nextCapture.tool = .regionHighlight
            try check(nextCapture.style == ShapeStyle(rgb: ShapeStyle.palette[4], width: 6) && chosen(palettes[8][4]))
            try check(scroll.mode == .automatic && scrollButton.title == modes[1])
            try check(pinButton.title == pins[0])
            try render(view, buttons + actions, to: URL(fileURLWithPath: args[1]).appendingPathComponent("\(lang)-automatic.png"))
            var session = ScrollPolicy(heightInPoints: 200, mode: scroll.mode)
            try check(session.target == nil && session.acceptFirstFrame(at: .zero))
            try check(session.target != nil)
            session.toggle(at: .seconds(1))
            session.cancel()
            view.reload()
            try check(session.mode == .manual && scroll.mode == .automatic && scrollButton.title == modes[1])
            var next = ScrollPolicy(heightInPoints: 200, mode: scroll.mode)
            try check(next.acceptFirstFrame(at: .zero) && next.target != nil)
            try choose(0, in: scrollButton)
            try check(next.mode == .automatic && scroll.mode == .manual && scrollButton.title == modes[0])
            var manual = ScrollPolicy(heightInPoints: 200, mode: scroll.mode)
            try check(manual.acceptFirstFrame(at: .zero) && manual.target == nil)
        }
        print("PASS capture settings \(lang) \(args[4])")
    }

    static func choose(_ index: Int, in button: NSPopUpButton) throws {
        try check(button.itemArray.indices.contains(index))
        button.selectItem(at: index)
        try send(button.action, to: button.target, from: button)
    }

    // Deliver the actual wired selector directly, without application event dispatch.
    static func send(_ action: Selector?, to target: AnyObject?, from sender: AnyObject) throws {
        guard let action, let target = target as? NSObject, target.responds(to: action) else { throw Failure(line: #line) }
        _ = target.perform(action, with: sender)
    }

    static func render(_ view: CaptureSettingsView, _ buttons: [NSButton], to url: URL) throws {
        try check(view.window == nil && view.superview == nil)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 2,
                                      pixelsHigh: Int(view.bounds.height) * 2, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                      bitsPerPixel: 0) else { throw Failure(line: #line) }
        bitmap.size = view.bounds.size
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw Failure(line: #line) }
        let frames = buttons.map { view.convert($0.bounds, from: $0) }
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            NSColor.windowBackgroundColor.setFill()
            view.bounds.fill()
            // Detached buttons can omit their native cells during recursive display.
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
        for x in [0, bitmap.pixelsWide - 1] {
            for y in [0, bitmap.pixelsHigh - 1] {
                try check(bitmap.colorAt(x: x, y: y)?.alphaComponent == 1, "Incomplete offscreen background")
            }
        }
        for frame in frames {
            // Require dark text in the leading half, excluding the arrow and bezel.
            let start = Int(frame.minX * 2) + 16
            let top = Int((view.bounds.height - frame.maxY) * 2) + 10
            try check(start >= 0 && start < Int(frame.midX * 2) && frame.midX * 2 < CGFloat(bitmap.pixelsWide)
                      && top >= 0 && top + 32 <= bitmap.pixelsHigh)
            var ink = 0
            for y in top..<(top + 32) {
                for x in start..<Int(frame.midX * 2) where (bitmap.colorAt(x: x, y: y)?.brightnessComponent ?? 1) < 0.5 {
                    ink += 1
                }
            }
            try check(ink > 50, "Missing button title in offscreen output")
        }
        guard let data = bitmap.representation(using: .png, properties: [:]),
              let png = ScreenshotFile.rasterOnlyPNG(data) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url, options: .atomic)
    }
}
