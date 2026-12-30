import AppKit

/// Unattached AppKit views and synthetic event coordinates only.
@main
@MainActor
final class ShapeStyleAlbum {
    private let scale = CGFloat(Int(CommandLine.arguments[2])!)
    private let host = NSView(frame: CGRect(x: 0, y: 0, width: 726, height: 256))
    private let bar = ShotToolbar(contents: .regionActions, regionScroll: true) { _ in }
    private var tool = ShotToolbarTool.rectangle
    private var style = ShapeStyle()
    private var tracking = [Bool]()
    private lazy var panel: ShapeStyleControls = ShapeStyleControls(compact: true) { [unowned self] value in
        style = value
        guard let annotation = tool.annotationTool else { fail("missing annotation tool") }
        panel.update(value, tool: annotation)
    }
    private var dial: NSView {
        guard let annotation = tool.annotationTool,
              let dial = panel.subviews.first(where: { $0.accessibilityIdentifier() == "\(annotation.rawValue).width" })
        else { fail("missing dial") }
        return dial
    }
    private var swatches: [NSButton] { panel.subviews.compactMap { $0 as? NSButton } }
    private var hint: NSView? { host.subviews.first { $0 !== bar && $0 !== panel } }

    private func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("FAIL style panel: \(message)\n".utf8))
        exit(EXIT_FAILURE)
    }

    static func main() throws {
        let album = ShapeStyleAlbum()
        album.host.addSubview(album.bar)
        album.host.addSubview(album.panel)
        album.panel.tracking = { [unowned album] in album.tracking.append($0) }
        print("STYLE", CommandLine.arguments.last!, Int(album.scale))
        try album.placement()
        try album.palette()
        try album.interaction()
        try album.editor()
        try album.compatibility()
    }

    private func place(_ tool: ShotToolbarTool, width: Int = 4, x: CGFloat = 36, y: CGFloat = 172, scroll: Bool = true) {
        self.tool = tool
        style = ShapeStyle(width: width)
        bar.setRegionScrollVisible(scroll)
        bar.update(state: .init(selectedTool: tool, canScroll: scroll, canOutput: true))
        bar.frame = CGRect(origin: CGPoint(x: x, y: y), size: bar.preferredSize)
        bar.layout()
        guard let annotation = tool.annotationTool else { fail("missing annotation tool") }
        panel.update(style, tool: annotation)
        let anchor = bar.frame.minX + bar.centerX(for: tool)!
        panel.placeCompact(beside: bar.frame, anchorX: anchor, in: host.bounds)
        let mosaic = tool == .mosaic
        precondition(panel.intrinsicContentSize == CGSize(width: mosaic ? 46 : 156, height: 46))
        let above = panel.frame.minY > bar.frame.maxY
        let offset: CGFloat = mosaic ? 23 : (above ? 28 : 25)
        let expectedX = max(host.bounds.minX, min(anchor - offset, host.bounds.maxX - (mosaic ? 46 : 160)))
        guard panel.frame.size == CGSize(width: mosaic ? 46 : 160, height: 52),
              host.bounds.contains(panel.frame), panel.frame.minX == expectedX,
              panel.frame.maxY == bar.frame.minY - 7 || panel.frame.minY == bar.frame.maxY + (mosaic ? 7 : 3)
        else { fail("wrong \(tool) frame \(panel.frame) for anchor \(anchor)") }
        precondition(dial.frame.size == CGSize(width: 37, height: 33))
        precondition(dial.frame.midX == (mosaic ? 23 : 28.5))
        precondition(swatches.filter { !$0.isHidden }.count == (mosaic ? 0 : 8))
        let target = host.convert(CGPoint(x: dial.bounds.midX, y: dial.bounds.midY), from: dial)
        precondition(host.hitTest(target) === dial)
    }

    private func placement() throws {
        for scroll in [true, false] {
            for tool in [ShotToolbarTool.rectangle, .circle, .line, .arrow, .pen, .highlighter, .mosaic, .regionHighlight, .text] {
                let width = tool == .mosaic ? 16 : (tool == .text ? 24 : (tool == .highlighter ? 20 : 4))
                for x: CGFloat in [0, scroll ? 72 : 108] {
                    for y: CGFloat in [16, 172] {
                        place(tool, width: width, x: x, y: y, scroll: scroll)
                        let anchor = x + bar.centerX(for: tool)!
                        let top = panel.frame.minY > bar.frame.maxY
                        let pixels = try render()
                        let midY = panel.frame.minY + (top ? 29 : 23)
                        let sampleY = pixels.height - 1 - Int(midY * scale)
                        let filled = (0..<pixels.width).filter { pixel(pixels, $0, sampleY) >> 16 < 112 }
                        guard filled.first == Int(panel.frame.minX * scale),
                              filled.last == Int(panel.frame.maxX * scale) - 1 else { fail("capsule width \(tool)") }
                        // Sample the interior and measure the center of the entire visible base,
                        // allowing a pixel for antialiasing at each triangular edge.
                        let tip = top ? panel.frame.minY + 4.5 : panel.frame.maxY - 4.5
                        precondition(rgb(pixels, anchor, tip) == 0x2D3137)
                        let row = top ? panel.frame.minY + 5.5 : panel.frame.maxY - 5.5
                        let ink = (-9...9).filter { rgb(pixels, anchor + CGFloat($0), row) >> 16 < 180 }
                        precondition((10...13).contains(ink.count) && abs(ink.first! + ink.last!) <= 1)
                        if x == 0 && y == 172 && scroll { try save(pixels, "below-\(tool.rawValue)") }
                        if x > 0 && y == 16 && !scroll { try save(pixels, "above-\(tool.rawValue)") }
                    }
                }
            }
        }
        print("PASS 72 positions, both sides, visible and hidden scrolling, actual pointer ink and dial hits")
    }

    private func palette() throws {
        place(.rectangle)
        let original = swatches.map(\.frame)
        for (i, button) in swatches.enumerated() {
            let x = CGFloat(64 + (i % 4) * 21)
            let y = 11.5 + CGFloat(i / 4) * 19
            precondition(button.frame == CGRect(x: x, y: y, width: 16, height: 16))
            let center = host.convert(CGPoint(x: 8, y: 8), from: button)
            precondition(host.hitTest(center) === button)
            button.performClick(nil)
            let selected = swatches.filter { $0.accessibilityValue() as? String == String(localized: "toolbar.selected") }
            precondition(selected.count == 1 && selected.first === button && original == swatches.map(\.frame))
            let color = ShapeStyle.palette[i]
            let bitmap = try render()
            precondition(rgb(bitmap, center.x, center.y) == color && style.rgb == color)
            try save(bitmap, "color-\(i)")
            let test = bitmapContext(64, 64)
            test.setFillColor(gray: 0.5, alpha: 1)
            test.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            var document = EditorDocument(crop: test.makeImage()!)
            document.markup.commit(ShapeMark(rect: CGRect(x: 10, y: 10, width: 44, height: 44), style: style), replacing: nil)
            test.draw(document.renderedImage()!, in: CGRect(x: 0, y: 0, width: 64, height: 64))
            precondition(pixel(test, 10, 32) == color)
        }
        for i in swatches.indices {
            let button = swatches[i]
            button.mouseEntered(with: event(.mouseMoved))
            precondition(hint != nil && host.bounds.contains(hint!.frame))
            let bitmap = try render()
            verifyHint(bitmap, expected: [button.title])
            try save(bitmap, "hover-color-\(i)")
            button.mouseExited(with: event(.mouseMoved))
            precondition(hint == nil)
        }
        print("PASS 8 palette hits, unique selection, fixed centers and exported mark colors")
    }

    private func event(_ type: NSEvent.EventType, _ dx: CGFloat = 0, _ dy: CGFloat = 0) -> NSEvent {
        let center = dial.convert(CGPoint(x: dial.bounds.midX + dx, y: dial.bounds.midY + dy), to: nil)
        return NSEvent.mouseEvent(with: type, location: center, modifierFlags: [], timestamp: 0,
                                  windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func interaction() throws {
        place(.rectangle)
        dial.mouseEntered(with: event(.mouseMoved))
        let help = hint!
        if CommandLine.arguments.last == "(zh-Hans)" { precondition(help.frame.size == CGSize(width: 139, height: 40)) }
        print("hint", help.frame)
        try dialExample("hover")
        dial.mouseDown(with: event(.leftMouseDown))
        for (dx, dy, expected) in [(3, 0, 4), (4, 0, 5), (0, 8, 6), (0, -8, 2), (-8, 0, 2), (4, -4, 4), (4, 4, 6)] {
            dial.mouseDragged(with: event(.leftMouseDragged, CGFloat(dx), CGFloat(dy)))
            precondition(style.width == expected && hint != nil && dial.accessibilityValue() as? String == "\(expected) px")
        }
        try dialExample("drag-inside")
        dial.mouseDragged(with: event(.leftMouseDragged, 14))
        precondition(hint == nil && style.width == 7)
        try save(render(), "drag-outside")
        dial.mouseDragged(with: event(.leftMouseDragged, 8))
        precondition(hint != nil && style.width == 6)
        try dialExample("reentry")
        dial.mouseDragged(with: event(.leftMouseDragged, 40))
        dial.mouseUp(with: event(.leftMouseUp, 40))
        precondition(hint == nil && style.width == 14 && tracking == [true, false])
        try save(render(), "released")
        for (tool, minimum, maximum) in [(ShotToolbarTool.rectangle, 1, 9999), (.circle, 1, 9999), (.line, 1, 9999), (.arrow, 1, 9999), (.pen, 1, 9999), (.highlighter, 5, 9999), (.text, 8, 144), (.mosaic, 4, 64), (.regionHighlight, 0, 9999)] {
            place(tool, width: minimum)
            dial.mouseDown(with: event(.leftMouseDown))
            dial.mouseDragged(with: event(.leftMouseDragged, -500))
            precondition(style.width == minimum)
            dial.mouseDragged(with: event(.leftMouseDragged, 50000))
            precondition(style.width == maximum && hint == nil)
            dial.mouseUp(with: event(.leftMouseUp, 50000))
            dial.mouseEntered(with: event(.mouseMoved))
            let suffix = tool == .text ? "pt" : "px"
            precondition(dial.accessibilityValue() as? String == "\(maximum) \(suffix)")
            try dialExample("maximum-\(tool.rawValue)")
            dial.mouseExited(with: event(.mouseMoved))
        }
        for (x, y) in [(0, 70), (110, 16), (0, 125)] {
            place(.rectangle, x: CGFloat(x), y: CGFloat(y))
            dial.mouseEntered(with: event(.mouseMoved))
            try dialExample("edge-\(x)-\(y)")
            dial.mouseExited(with: event(.mouseMoved))
        }
        for size in [1, 4, 8, 16, 20, 100, 9999] {
            place(.rectangle, width: size)
            let bitmap = try render()
            let center = host.convert(CGPoint(x: dial.bounds.midX, y: dial.bounds.midY), from: dial)
            let x = Int(center.x * scale)
            let y = bitmap.height - 1 - Int(center.y * scale)
            let d = Int(14 * scale)
            let row = ((x - d)..<(x + d)).map { pixel(bitmap, $0, y) >> 16 }
            let dot = row.indices.filter { row[$0] > 190 }
            if size >= 100 {
                precondition(dot.count == Int(23 * scale) - 2)
                for (edge, step) in [(dot.first!, -1), (dot.last!, 1)] {
                    precondition(row[edge + step] < 75 && row[edge + 2 * step] > 160)
                }
            } else {
                let expected = [1: 6, 4: 8, 8: 11, 16: 16, 20: 18]
                precondition(abs(dot.count - expected[size]! * Int(scale)) <= 1)
            }
            try save(bitmap, "size-\(size)")
        }
        print("PASS 4 pt steps, drag inside/outside/reentry/release, limits and px/pt")
    }

    private func editor() throws {
        panel.isHidden = true
        bar.isHidden = true
        let editor = ShapeStyleControls(compact: false) { _ in }
        host.addSubview(editor)
        for tool in [AnnotationHandoff.Tool.rectangle, .ellipse, .line, .arrow, .pen, .highlighter, .mosaic, .regionHighlight, .text] {
            editor.update(ShapeStyle(width: tool == .text ? 24 : 16), tool: tool)
            editor.frame = CGRect(origin: CGPoint(x: 100, y: 100), size: editor.intrinsicContentSize)
            precondition(editor.frame.size == CGSize(width: tool == .mosaic ? 260 : 334, height: 34))
            precondition(editor.subviews.compactMap { $0 as? NSSlider }.count == 1)
            try save(render(), "editor-\(tool.rawValue)")
        }
        print("PASS independent editor slider and geometry")
        editor.removeFromSuperview()
    }

    private func compatibility() throws {
        let prior = [0xFF3B30, 0xFF9500, 0xFFCC00, 0x34C759, 0x007AFF, 0xAF52DE]
        let presets = [0xFF4A4D, 0xFF9349, 0xFFD64B, 0x1DCF69, 0x008EF7, 0xDD3AE8, 0x000000, 0xFFFFFF]
        for compact in [true, false] {
            var selected = ShapeStyle()
            let control = ShapeStyleControls(compact: compact) { selected = $0 }
            host.addSubview(control)
            bar.isHidden = !compact
            bar.frame.origin = CGPoint(x: 72, y: 172)
            let buttons = control.subviews.compactMap { $0 as? NSButton }
            precondition(buttons.map(\.tag) == presets)
            let name = compact ? "compact" : "editor"
            let anchor = bar.frame.minX + bar.centerX(for: .rectangle)!
            func update() {
                control.update(selected)
                if compact {
                    control.placeCompact(beside: bar.frame, anchorX: anchor, in: host.bounds)
                } else {
                    control.frame.size = control.intrinsicContentSize
                    control.frame.origin = CGPoint(x: host.bounds.midX - control.frame.width / 2, y: 100)
                }
            }
            for (i, rgb) in (prior + presets + [0x356ABC]).enumerated() {
                selected = ShapeStyle(rgb: rgb, width: 4)
                update()
                let custom = !presets.contains(rgb)
                let base: CGFloat = compact ? 160 : 334
                precondition(control.frame.width == base + (custom ? 22 : 0))
                let positions = buttons.map(\.frame)
                let marker = control.subviews.first { $0.accessibilityIdentifier() == "rectangle.currentColor" }
                func checkSelection() throws {
                    let active = control.subviews.filter {
                        !$0.isHidden && $0.accessibilityValue() as? String == String(localized: "toolbar.selected")
                    }
                    precondition(active.count == 1)
                    let color = active[0]
                    if !presets.contains(selected.rgb) {
                        precondition(color === marker && !(color is NSControl) && !color.acceptsFirstResponder)
                        precondition(color.accessibilityLabel() == selected.hex && color.accessibilityRole() == .image)
                        precondition(control.bounds.contains(color.frame))
                        precondition(!control.subviews.contains { $0 !== color && !$0.isHidden && $0.frame.intersects(color.frame) })
                    } else {
                        precondition((color as? NSButton)?.tag == selected.rgb && marker?.isHidden != false)
                    }
                    let point = host.convert(CGPoint(x: color.bounds.midX, y: color.bounds.midY), from: color)
                    let bitmap = try render()
                    precondition(rgbAt(bitmap, point) == selected.rgb)
                    for button in buttons {
                        let hit = host.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)
                        precondition(host.hitTest(hit) === button && rgbAt(bitmap, hit) == button.tag)
                    }
                }
                try checkSelection()
                if i == 0 || i == 14 { try save(render(), "\(name)-\(i == 0 ? "legacy" : "custom")") }
                if compact {
                    let knob = control.subviews.first { $0.accessibilityIdentifier() == "rectangle.width" }!
                    precondition(knob.accessibilityPerformIncrement())
                } else {
                    let slider = control.subviews.compactMap { $0 as? NSSlider }.first!
                    slider.doubleValue = log(5)
                    precondition(slider.sendAction(slider.action, to: slider.target))
                }
                precondition(selected == ShapeStyle(rgb: rgb, width: 5))
                update()
                try checkSelection()
                let index = i % 8
                buttons[index].performClick(nil)
                precondition(selected == ShapeStyle(rgb: presets[index], width: 5))
                update()
                precondition(control.frame.width == base && buttons.map(\.frame) == positions)
                if compact && control.frame.minX + 25 != anchor { fail("anchor moved when changing color") }
                try checkSelection()
            }
            control.removeFromSuperview()
        }
        print("PASS both surfaces, six old, eight presets, custom, width-only retention, replacement and hits")
    }

    private func rgbAt(_ bitmap: CGContext, _ point: CGPoint) -> Int {
        rgb(bitmap, point.x, point.y)
    }
}

private extension ShapeStyleAlbum {
    func dialExample(_ name: String) throws {
        let help: String = switch tool {
        case .text: String(localized: "toolbar.fontSize.drag")
        case .mosaic: String(localized: "mosaic.size.drag")
        default: String(localized: "shape.width.drag")
        }
        let split = help.firstIndex { $0 == "," || $0 == "，" }!
        let lines = [String(help[...split]), help[help.index(after: split)...].trimmingCharacters(in: .whitespaces)]
        let bitmap = try render()
        verifyHint(bitmap, expected: lines)
        try save(bitmap, name)
    }

    // Compare each row against the complete localized glyph mask drawn into
    // an unclipped reference bitmap. A matching accessibility string or box
    // alone cannot detect text wrapped into an invisible third line.
    func verifyHint(_ bitmap: CGContext, expected: [String]) {
        let rect = hint!.frame
        precondition(host.bounds.contains(rect) && !bar.frame.intersects(rect) && !panel.frame.intersects(rect))
        precondition(host.hitTest(CGPoint(x: rect.midX, y: rect.midY)) === host)
        precondition(rect.height == CGFloat(10 + 15 * expected.count))
        let reference = bitmapContext(bitmap.width, bitmap.height)
        reference.scaleBy(x: scale, y: scale)
        reference.translateBy(x: rect.minX, y: rect.maxY)
        reference.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: reference, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor(white: 240 / 255, alpha: 1)
        ]
        let top = host.bounds.height - rect.maxY
        reference.setFillColor(red: 45 / 255, green: 49 / 255, blue: 55 / 255, alpha: 1)
        reference.fill(CGRect(origin: .zero, size: rect.size))
        for (index, value) in expected.enumerated() {
            let line = value as NSString
            let size = line.size(withAttributes: attributes)
            precondition(size.width <= rect.width - 18 && size.height <= 15, value)
            let start = top + CGFloat(5 + index * 15)
            let row = CGRect(x: rect.minX + 4, y: start, width: rect.width - 8, height: 15)
            line.draw(at: CGPoint(x: (rect.width - size.width) / 2, y: row.midY - top - size.height / 2),
                      withAttributes: attributes)
            var glyphs = 0
            for y in Int(row.minY * scale)..<Int(row.maxY * scale) {
                for x in Int(row.minX * scale)..<Int(row.maxX * scale) {
                    let ink = pixel(reference, x, y) >> 16 > 125
                    precondition((pixel(bitmap, x, y) >> 16 > 125) == ink, "\(value) at \(x),\(y)")
                    if ink { glyphs += 1 }
                }
            }
            precondition(glyphs > value.count)
        }
    }

    func bitmapContext(_ width: Int, _ height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    func pixel(_ bitmap: CGContext, _ x: Int, _ y: Int) -> Int {
        let data = bitmap.data!.assumingMemoryBound(to: UInt8.self)
        let index = y * bitmap.bytesPerRow + x * 4
        return Int(data[index]) << 16 | Int(data[index + 1]) << 8 | Int(data[index + 2])
    }

    func rgb(_ bitmap: CGContext, _ x: CGFloat, _ y: CGFloat) -> Int {
        pixel(bitmap, Int(x * scale), bitmap.height - 1 - Int(y * scale))
    }

    func render() throws -> CGContext {
        let context = bitmapContext(Int(host.bounds.width * scale), Int(host.bounds.height * scale))
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(red: 0.82, green: 0.86, blue: 0.92, alpha: 1)
        context.fill(host.bounds)
        func paint(_ view: NSView) {
            precondition(view.window == nil)
            context.saveGState()
            NSGraphicsContext.saveGraphicsState()
            let frame = host.convert(view.bounds, from: view)
            context.translateBy(x: frame.minX, y: view.isFlipped ? frame.maxY : frame.minY)
            if view.isFlipped { context.scaleBy(x: 1, y: -1) }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: view.isFlipped)
            if let layer = view.layer, layer.backgroundColor != nil { layer.render(in: context) }
            if let slider = view as? NSSlider, let cell = slider.cell as? NSSliderCell {
                slider.layoutSubtreeIfNeeded()
                precondition(slider.bounds.contains(cell.knobRect(flipped: slider.isFlipped)))
                precondition(cell.barRect(flipped: slider.isFlipped).width == slider.bounds.width)
                cell.draw(withFrame: slider.bounds, in: slider)
            } else {
                view.draw(view.bounds)
            }
            NSGraphicsContext.restoreGraphicsState()
            context.restoreGState()
            // The button has already drawn its template. AppKit may also
            // expose an internal image view after layout.
            if view is NSButton { return }
            for child in view.subviews where !child.isHidden { paint(child) }
        }
        for view in host.subviews where !view.isHidden { paint(view) }
        if !bar.isHidden { checkIconOpacity(in: context) }
        return context
    }

    // Rasterize each SVG independently on clear pixels, then predict one
    // source-over pass. This covers partial fills and antialiased edges.
    func checkIconOpacity(in result: CGContext) {
        let fills = ["tool.mosaic": 0.32, "output.editor": 0.23, "scroll": 0.28, "output.copy": 0.28]
        let side = Int(24 * scale)
        let background = [43, 47, 53]
        guard let pixels = result.data?.assumingMemoryBound(to: UInt8.self),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { fail("missing bitmap or color space") }
        for button in bar.subviews.compactMap({ $0 as? NSButton }) where !button.isHidden {
            let id = button.accessibilityIdentifier()
            guard let image = button.image, image.isTemplate,
                  let tint = button.contentTintColor?.usingColorSpace(.sRGB), tint.alphaComponent == 1 else {
                fail("\(id) needs a template and an opaque tint")
            }
            guard let mask = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                       bytesPerRow: side * 4, space: space,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let alpha = mask.data?.assumingMemoryBound(to: UInt8.self) else { fail("\(id) mask unavailable") }
            mask.scaleBy(x: scale, y: scale)
            let slot = CGRect(x: 0, y: 0, width: 24, height: 24)
            mask.clear(slot)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: mask, flipped: false)
            image.draw(in: slot)
            NSGraphicsContext.restoreGraphicsState()
            let foreground = [tint.redComponent, tint.greenComponent, tint.blueComponent].map { Int(($0 * 255).rounded()) }
            let frame = host.convert(button.bounds, from: button)
            guard host.bounds.contains(frame), frame.width >= 24, frame.height >= 24 else { fail("\(id) clipped") }
            let left = Int((frame.midX - 12) * scale)
            let top = Int((host.bounds.height - frame.midY - 12) * scale)
            let fill = fills[id].map { Int(($0 * 255).rounded()) }
            var fillPixels = 0
            var edges = 0
            for y in 0..<side {
                for x in 0..<side {
                    let a = Int(alpha[y * mask.bytesPerRow + x * 4 + 3])
                    if let fill, abs(a - fill) <= 1 { fillPixels += 1 }
                    if a > 0 && a < 255 { edges += 1 }
                    let i = (top + y) * result.bytesPerRow + (left + x) * 4
                    for channel in 0..<3 {
                        let expected = (foreground[channel] * a + background[channel] * (255 - a) + 127) / 255
                        let actual = Int(pixels[i + channel])
                        guard abs(actual - expected) <= 2 else {
                            fail("\(id) at \(x),\(y) alpha=\(a), channel=\(channel), expected=\(expected), actual=\(actual)")
                        }
                    }
                }
            }
            guard edges > 0 else { fail("\(id) missing antialiasing") }
            if let fill, fillPixels < 8 { fail("\(id) expected alpha \(fill), found only \(fillPixels) pixels") }
        }
    }

    func save(_ context: CGContext, _ name: String) throws {
        let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
        let data = bitmap.representation(using: .png, properties: [:])!
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        try ScreenshotFile.rasterOnlyPNG(data)!.write(to: directory.appendingPathComponent(name + ".png"))
    }
}
