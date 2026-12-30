import AppKit

extension ShotToolbarLayoutSmoke {
    // Use the real overlay, controls, canvas, and frame models. Stop at the
    // callbacks that would open a panel or start a live screen stream.
    static func checkPinEntry() throws {
        let screen = CGRect(x: 0, y: 0, width: 548, height: 308)
        let image = pinBitmap(screen.size)
        image.draw(LakeScene(night: false, scale: 1).draw(), in: screen)
        let snapshot = image.makeImage()!
        let pixels = CGSize(width: snapshot.width, height: snapshot.height)
        for mode in PinMode.allCases {
            var pins = 0
            var outputs: [ShotToolbarOutput] = []
            let view = SelectionOverlayView(image: snapshot, displayID: 4, onPointerDown: { _, _ in },
                                            onPointerMove: { _ in }, onPointerUp: { _, _ in },
                                            onShiftChanged: { _ in }, onZoomIn: {}, onZoomOut: {}, onCopyColor: {},
                                            onOutput: { outputs.append($0) }, onFullScreen: { _ in }, onRestore: { _ in },
                                            onCancel: { preconditionFailure() })
            view.frame = screen
            view.pixelScale = scale
            view.pinMode = mode
            view.showsWaitingHint = false
            view.setMagnifierVisible(false)
            view.onPin = { pins += 1 }
            view.onScroll = { preconditionFailure() }
            func select(_ rect: CGRect) {
                view.selection = rect
                view.selectedPixels = SelectionSize.pixels(for: rect, in: screen, image: pixels)
                view.showsRegionToolbar = true
                view.layout()
            }
            select(screen)
            let bar = view.subviews.compactMap { $0 as? ShotToolbar }.first!
            let pin = view.subviews.compactMap { $0 as? PinButton }.first!
            let size = view.subviews.compactMap { $0 as? SelectionSizeControl }.first!
            let notice = view.subviews.first { $0.accessibilityIdentifier() == "pin.notice" } as? NSTextField
            let label = mode == .live ? String(localized: "pin.live.create") : String(localized: "pin.create")
            precondition(pin.accessibilityIdentifier() == "pin.create" && pin.accessibilityLabel() == label && pin.toolTip == label)
            precondition(pin.image?.size == CGSize(width: 24, height: 24) && pin.image?.isTemplate == true)
            precondition(pin.image?.tiffRepresentation == ShotIcons.load(named: "Pin")!.tiffRepresentation)
            precondition((notice != nil) == (mode == .live))
            func button(_ id: String) -> NSButton {
                bar.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == id }!
            }
            func check(_ name: String) throws {
                view.layout()
                bar.layout()
                let styles = view.subviews.compactMap { $0 as? ShapeStyleControls }.first
                let controls = [bar, pin, size, notice, styles].compactMap { $0 as NSView? }.filter { !$0.isHidden }
                for (index, item) in controls.enumerated() {
                    precondition(screen.contains(item.frame), "\(name) clipped \(item.frame)")
                    for other in controls.dropFirst(index + 1) {
                        precondition(!item.frame.intersects(other.frame), "\(name) \(item.frame) overlaps \(other.frame)")
                    }
                }
                if !view.waitingForPin {
                    for target in [pin, button("output.copy")] as [NSButton] {
                        for dx: CGFloat in [-15, 0, 15] {
                            for dy: CGFloat in [-15, 0, 15] {
                                let hit = view.convert(CGPoint(x: target.bounds.midX + dx, y: target.bounds.midY + dy), from: target)
                                precondition(view.hitTest(hit) === target, "\(name) missed \(target.accessibilityIdentifier())")
                            }
                        }
                    }
                    let lock = size.subviews.first { $0.accessibilityIdentifier() == "selection.lock" }!
                    let point = view.convert(CGPoint(x: lock.bounds.midX, y: lock.bounds.midY), from: lock)
                    precondition(view.hitTest(point) === lock)
                    if let styles, !styles.isHidden {
                        let dial = styles.subviews.first { $0.accessibilityIdentifier().hasSuffix(".width") }!
                        let center = view.convert(CGPoint(x: dial.bounds.midX, y: dial.bounds.midY), from: dial)
                        precondition(view.hitTest(center) === dial)
                    }
                }
                print(name, mode.rawValue, "pin", pin.frame, "bar", bar.frame, "size", size.frame,
                      "panel", styles?.frame ?? .zero, "notice", notice?.frame ?? .zero)
                try renderPin(view, pin: pin, name: mode.rawValue + "-" + name)
            }

            func t() -> NSEvent {
                NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                 context: nil, characters: "t", charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17)!
            }
            precondition(pin.frame == CGRect(x: 508, y: 268, width: 32, height: 32))
            let scaledHeight = 44 * screen.width / 618
            precondition(abs(bar.frame.minX) < 0.01 && abs(bar.frame.width - screen.width) < 0.01)
            precondition(abs(bar.frame.maxY - 260) < 0.01 && abs(bar.frame.height - scaledHeight) < 0.01)
            try check("fullscreen")
            pin.highlight(true)
            try check("pressed")
            pin.highlight(false)
            pin.performClick(nil)
            view.keyDown(with: t())
            precondition(pins == 2 && outputs.isEmpty)
            button("tool.rectangle").performClick(nil)
            try check("fullscreen-style")
            func checkHover(_ name: String) throws {
                guard let notice else { return }
                func fail(_ reason: String) -> Never {
                    FileHandle.standardError.write(Data("FAIL \(name) \(reason)\n".utf8))
                    exit(EXIT_FAILURE)
                }
                guard let panel = view.subviews.compactMap({ $0 as? ShapeStyleControls }).first,
                      let dial = panel.subviews.first(where: { $0.accessibilityIdentifier() == "rectangle.width" }),
                      panel.frame.size == CGSize(width: 160, height: 52), dial.frame.midX == 28.5,
                      panel.frame.minX == max(0, bar.frame.minX + 26 * bar.frame.width / bar.bounds.width
                          - (panel.frame.minY > bar.frame.maxY ? 28 : 25)) else { fail("shared panel layout") }
                let point = CGPoint(x: dial.bounds.midX, y: dial.bounds.midY)
                let center = view.convert(point, from: dial)
                let old = Set(view.subviews.map(ObjectIdentifier.init))
                let rest = notice.frame
                guard view.hitTest(center) === dial,
                      let hover = NSEvent.mouseEvent(with: .mouseMoved, location: dial.convert(point, to: nil),
                                                    modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                    eventNumber: 0, clickCount: 1, pressure: 1) else { fail("dial hit") }
                dial.mouseEntered(with: hover)
                guard let hint = view.subviews.first(where: { !old.contains(ObjectIdentifier($0)) }) else { fail("no help") }
                for phase in ["immediate", "relayout"] {
                    if phase == "relayout" { view.layout(); bar.layout() }
                    let blocked = [bar, pin, size, panel, hint].contains { notice.frame.intersects($0.frame) }
                    let chips = panel.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
                    let hits = chips.filter {
                        let mid = CGPoint(x: $0.bounds.midX, y: $0.bounds.midY)
                        return view.hitTest(view.convert(mid, from: $0)) === $0
                    }
                    print("HOVER", name, phase, "help", hint.frame, "notice", notice.frame,
                          "overlap", hint.frame.intersection(notice.frame), "colors", hits.count)
                    let copy = button("output.copy")
                    let copyCenter = view.convert(CGPoint(x: copy.bounds.midX, y: copy.bounds.midY), from: copy)
                    guard !blocked, screen.contains(hint.frame), screen.contains(notice.frame),
                          hits.count == 8, view.hitTest(center) === dial,
                          view.hitTest(copyCenter) === copy,
                          view.hitTest(CGPoint(x: pin.frame.midX, y: pin.frame.midY)) === pin,
                          view.hitTest(CGPoint(x: hint.frame.midX, y: hint.frame.midY)) !== hint else {
                        fail("overlap or lost hit during \(phase)")
                    }
                }
                try renderPin(view, pin: pin, name: name)
                dial.mouseExited(with: hover)
                guard hint.superview == nil && notice.frame == rest else { fail("help failed to dismiss or notice did not return") }
            }
            try checkHover("fullscreen-hover")
            if let notice {
                precondition(notice.frame.minY == screen.minY + 12 && notice.frame.minX >= size.frame.maxX + 8)
            }
            view.canvas!.keyDown(with: t())
            precondition(pins == 3)
            if mode == .live {
                view.waitingForPin = true
                precondition(!pin.isEnabled && notice?.stringValue == String(localized: "pin.live.waiting"))
                view.keyDown(with: t())
                pin.performClick(nil)
                precondition(pins == 3 && view.hitTest(CGPoint(x: pin.frame.midX, y: pin.frame.midY)) === view)
                try check("waiting")
                view.waitingForPin = false
                precondition(pin.isEnabled && notice?.stringValue == String(localized: "pin.live.help"))
            }
            select(CGRect(x: 80, y: 36, width: 452, height: 224))
            precondition(pin.frame == CGRect(x: 40, y: 228, width: 32, height: 32))
            try check("left")
            select(CGRect(x: 40, y: 110, width: 400, height: 130))
            precondition(pin.frame == CGRect(x: 448, y: 208, width: 32, height: 32))
            try check("right")
            select(CGRect(x: 0, y: 80, width: 1, height: 36))
            button("tool.rectangle").performClick(nil)
            try check("tiny-style")
            if mode == .live {
                for height: CGFloat in [110, 92] {
                    select(CGRect(x: 80, y: 36, width: 452, height: height))
                    button("tool.rectangle").performClick(nil)
                    view.layout()
                    bar.layout()
                    try checkHover("height-\(Int(height))")
                }
            }
            select(screen)
            bar.layout()
            button("output.copy").performClick(nil)
            precondition(outputs == [.copy] && pins == 3)
        }
        try checkRepin(snapshot)
    }

    private static func checkRepin(_ snapshot: CGImage) throws {
        var document = EditorDocument(crop: snapshot, scale: scale)
        document.append(CGRect(x: 40, y: 44, width: 100, height: 40))
        let source = PinSource(displayID: 4, displaySize: CGSize(width: 548, height: 308), imageSize: document.size,
                               selection: CGRect(origin: .zero, size: document.size))!
        let still = PinFrame(document)!
        let live = PinFrame(sample: snapshot, source: source, markup: document.markup.redactionsOnly(), scale: scale)!
        precondition(still.document.markup.marks.count == 1 && live.document.markup.marks.isEmpty)
        for pin in [still, live] {
            let input = try EditorSource(sessionID: UUID(), image: pin.document.image,
                                         markup: pin.document.markup, scale: scale, surface: .pin)
            let handoff = try input.handoff(sourceDismissed: true, destinationFocused: true)
            var editor = try EditorDocument(source: input, accepted: handoff)
            editor.append(CGRect(x: 70, y: 100, width: 96, height: 60))
            var repinned: PinFrame?
            let toolbar = ShotToolbar(contents: .pinEditor) { action in
                precondition(action == .pin)
                repinned = PinFrame(editor)
            }
            toolbar.frame.size = toolbar.preferredSize
            toolbar.update(state: .init(canOutput: true))
            toolbar.layout()
            let again = toolbar.subviews.first { $0.accessibilityIdentifier() == "pin.again" } as! NSButton
            precondition(toolbar.hitTest(CGPoint(x: again.frame.midX, y: again.frame.midY)) === again)
            again.performClick(nil)
            precondition(repinned?.document.markup.marks == editor.markup.marks)
            precondition(repinned?.preview.width == snapshot.width && repinned?.preview.height == snapshot.height)
        }
        print("PASS static and live model handoff, editing and Pin Again action")
    }

    private static func pinBitmap(_ size: CGSize) -> CGContext {
        let c = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: scale, y: scale)
        return c
    }

    private static func renderPin(_ root: SelectionOverlayView, pin: PinButton, name: String) throws {
        let c = pinBitmap(root.bounds.size)
        func paint(_ view: NSView) {
            precondition(view.window == nil)
            let rect = root.convert(view.bounds, from: view)
            c.saveGState()
            NSGraphicsContext.saveGraphicsState()
            c.translateBy(x: rect.minX, y: view.isFlipped ? rect.maxY : rect.minY)
            if view.isFlipped { c.scaleBy(x: 1, y: -1) }
            if !view.bounds.isEmpty {
                c.scaleBy(x: rect.width / view.bounds.width, y: rect.height / view.bounds.height)
            }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: view.isFlipped)
            if let layer = view.layer, layer.backgroundColor != nil { layer.render(in: c) }
            view.draw(view.bounds)
            NSGraphicsContext.restoreGraphicsState()
            c.restoreGState()
            // NSButton.draw already paints its image. Recursing into AppKit's
            // internal image view would paint it again after a visibility change.
            if view is NSButton { return }
            for child in view.subviews where !child.isHidden && !child.frame.isEmpty { paint(child) }
        }
        paint(root)
        let bar = root.subviews.compactMap { $0 as? ShotToolbar }.first!
        checkPinToolbar(bar, in: root, rendered: c)
        let bitmap = NSBitmapImageRep(cgImage: c.makeImage()!)
        let data = bitmap.representation(using: .png, properties: [:])!
        let out = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("pin")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try ScreenshotFile.rasterOnlyPNG(data)!.write(to: out.appendingPathComponent(name + ".png"))
        if pin.isEnabled {
            let pixels = c.data!.assumingMemoryBound(to: UInt8.self)
            var count = 0
            let target = pin.isHighlighted ? 0x008EF7 : 0xE4E8EE
            for y in Int((root.bounds.height - pin.frame.maxY) * scale)..<Int((root.bounds.height - pin.frame.minY) * scale) {
                for x in Int(pin.frame.minX * scale)..<Int(pin.frame.maxX * scale) {
                    let i = y * c.bytesPerRow + x * 4
                    let rgb = Int(pixels[i]) << 16 | Int(pixels[i + 1]) << 8 | Int(pixels[i + 2])
                    if rgb == target { count += 1 }
                }
            }
            precondition(count > 8, "\(name) pin tint \(String(target, radix: 16)) \(count)")
        }
    }

    /// Compare with fresh, independently drawn buttons. Include the empty
    /// strips above and below each icon to catch a displaced second image.
    private static func checkPinToolbar(_ bar: ShotToolbar, in root: NSView, rendered: CGContext) {
        let buttons = bar.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
        let scrolling = buttons.contains { $0.accessibilityIdentifier() == "scroll" }
        let reference = ShotToolbar(contents: .regionActions, regionScroll: scrolling) { _ in }
        reference.update(state: bar.state)
        reference.frame = bar.frame
        reference.bounds = bar.bounds
        reference.layout()
        let fresh = reference.subviews.compactMap { $0 as? NSButton }
        precondition(fresh.count == buttons.count)
        for (actual, expected) in zip(buttons, fresh) {
            let id = expected.accessibilityIdentifier()
            precondition(actual.accessibilityIdentifier() == id && actual.frame == expected.frame)
            let frame = root.convert(actual.bounds, from: actual)
            precondition(root.hitTest(CGPoint(x: frame.midX, y: frame.midY)) === actual || (root as? SelectionOverlayView)?.waitingForPin == true)
            // Draw at the same fractional pixel origin and scale as the live bar.
            let sample = pinBitmap(root.bounds.size)
            sample.setFillColor(reference.layer!.backgroundColor!)
            sample.fill(root.bounds)
            NSGraphicsContext.saveGraphicsState()
            sample.translateBy(x: frame.minX, y: expected.isFlipped ? frame.maxY : frame.minY)
            let zoom = frame.width / expected.bounds.width
            let vertical = frame.height / expected.bounds.height
            sample.scaleBy(x: zoom, y: expected.isFlipped ? -vertical : vertical)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: sample, flipped: expected.isFlipped)
            expected.draw(expected.bounds)
            NSGraphicsContext.restoreGraphicsState()
            let left = Int(ceil((frame.minX + 6 * zoom) * scale))
            let right = Int(floor((frame.maxX - 6 * zoom) * scale))
            let top = Int(ceil((root.bounds.height - frame.maxY) * scale))
            let bottom = Int(floor((root.bounds.height - frame.minY) * scale))
            precondition(left >= 0 && top >= 0 && left < right && top < bottom)
            precondition(right <= rendered.width && bottom <= rendered.height)
            for row in top..<bottom {
                let expectedBytes = sample.data!.advanced(by: row * sample.bytesPerRow + left * 4)
                let actualBytes = rendered.data!.advanced(by: row * rendered.bytesPerRow + left * 4)
                precondition(memcmp(expectedBytes, actualBytes, (right - left) * 4) == 0, "\(id) row \(row)")
            }
        }
    }
}
