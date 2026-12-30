import AppKit

// The host disables live window discovery. Inject frozen entries into its
// hidden panels, then deliver all hover and Shift events through the overlay.
private extension RegionCaptureController {
    func installWindows(_ entries: [FinepinWindowTargets.Entry]) -> [SelectionOverlayView] {
        windowEntries = entries
        windowSelectionController = FinepinWindowSelectionController(targets: .init(frontToBack: entries))
        return panels.compactMap { $0.isVisible ? nil : $0.contentView as? SelectionOverlayView }
    }
}

extension RestoreSelectionSmoke {
    static func checkWindowMask(_ controller: RegionCaptureController, scale: CGFloat, album: URL) throws {
        let screen = CGRect(x: 0, y: 0, width: 640, height: 480)
        let front = CGRect(x: 101, y: 181, width: 400, height: 220)
        let back = CGRect(x: 360, y: 100, width: 420, height: 260)
        let leftPart = CGRect(x: 360, y: 100, width: 280, height: 260)
        let rightPart = CGRect(x: 0, y: 100, width: 140, height: 260)
        let blocker = CGRect(x: 240, y: 200, width: 60, height: 60)
        let entries: [FinepinWindowTargets.Entry] = [
            .init(id: 1, bounds: blocker, blockingSurface: true),
            .init(id: 2, bounds: front), .init(id: 3, bounds: back)
        ]
        let width = Int(screen.width * scale), height = Int(screen.height * scale)
        let space = try require(CGColorSpace(name: CGColorSpace.sRGB), "sRGB")
        func bitmap() throws -> CGContext {
            let c = try require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 4 * width, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "window image")
            c.scaleBy(x: scale, y: scale)
            return c
        }
        func frozen(offset: CGFloat) throws -> CGImage {
            let c = try bitmap()
            c.translateBy(x: -offset, y: 0)
            func fill(_ rect: CGRect, _ rgb: Int) {
                c.setFillColor(ShapeStyle(rgb: rgb).color)
                c.fill(rect)
            }
            fill(screen.offsetBy(dx: offset, dy: 0), 0x9DBCD0)
            for (rect, color) in [(back, 0x207A89), (front, 0x674ABA)] {
                fill(rect, 0xF6F7FB)
                fill(CGRect(x: rect.minX, y: rect.maxY - 36, width: rect.width, height: 36), color)
                for i in 0..<3 {
                    c.setFillColor(gray: 1, alpha: 0.75)
                    c.fillEllipse(in: CGRect(x: rect.minX + 14 + CGFloat(i * 16), y: rect.maxY - 23, width: 10, height: 10))
                }
                for (i, value) in [50, 98, 78, 120, 66, 96, 72, 116].enumerated() {
                    fill(CGRect(x: rect.minX + 28 + CGFloat(i * 44), y: rect.minY + 28,
                                width: 28, height: CGFloat(value)), color)
                }
            }
            fill(blocker, 0xEE9552)
            return try require(c.makeImage(), "occluded window frame")
        }
        let first = try frozen(offset: 0)
        let second = try frozen(offset: screen.width)
        func open() throws -> (SelectionOverlayView, SelectionOverlayView) {
            try check(controller.fixtureClosed)
            controller.presentSelection(for: [
                .init(frame: screen, scale: scale, id: 1, image: first),
                .init(frame: screen.offsetBy(dx: 640, dy: 0), scale: scale, id: 2, image: second)
            ], regionOnly: true)
            let overlays = controller.installWindows(entries)
            try check(overlays.count == 2)
            return (overlays[0], overlays[1])
        }
        var flags: NSEvent.ModifierFlags = []
        func event(_ type: NSEvent.EventType, _ view: SelectionOverlayView, _ point: CGPoint) throws -> NSEvent {
            let panel = try require(view.window, "pointer target")
            return try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0,
                                                 windowNumber: panel.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: 1), "pointer event")
        }
        func move(_ view: SelectionOverlayView, _ point: CGPoint) throws {
            view.mouseMoved(with: try event(.mouseMoved, view, point))
        }
        func toggle(_ view: SelectionOverlayView, _ point: CGPoint) throws {
            flags = [.shift]
            view.mouseDown(with: try event(.leftMouseDown, view, point))
            view.mouseUp(with: try event(.leftMouseUp, view, point))
        }
        let actual = try bitmap()
        let expected = try bitmap()
        func render(_ view: SelectionOverlayView, selected: [CGRect] = [], hover: CGRect? = nil,
                    save: String? = nil, line: Int = #line) throws {
            try check(view.selection == nil && !view.showsRegionToolbar && !view.isSelectionSizeDisabled)
            try check(view.selectedWindowRects == selected && view.hoveredWindowRect == hover,
                      "step \(line), got \(view.selectedWindowRects), \(String(describing: view.hoveredWindowRect))")
            view.showsWaitingHint = false
            view.setMagnifierVisible(false)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: actual, flipped: false)
            view.draw(screen)
            // Independent oracle: dim the entire frame, then restore frozen
            // pixels in each rectangle. Compare every pixel, including dashes,
            // clipped borders, intersections, and previously highlighted areas.
            NSGraphicsContext.current = NSGraphicsContext(cgContext: expected, flipped: false)
            let image = view.displayID == 1 ? first : second
            expected.draw(image, in: screen)
            expected.setFillColor(gray: 0, alpha: 0.6)
            expected.fill(screen)
            for rect in selected + [hover].compactMap({ $0 }) {
                expected.saveGState()
                expected.clip(to: rect)
                expected.draw(image, in: screen)
                expected.restoreGState()
            }
            NSColor.systemGreen.setStroke()
            for rect in selected { expected.stroke(rect, width: 3) }
            if let hover {
                NSColor.systemYellow.setStroke()
                let outline = NSBezierPath(rect: hover)
                outline.lineWidth = 2
                outline.setLineDash([6, 4], count: 2, phase: 0)
                outline.stroke()
            }
            let want = try require(expected.data, "reference data").assumingMemoryBound(to: UInt8.self)
            let got = try require(actual.data, "rendered data").assumingMemoryBound(to: UInt8.self)
            try check(actual.bytesPerRow == expected.bytesPerRow && actual.height == expected.height)
            let count = actual.height * actual.bytesPerRow
            if memcmp(want, got, count) != 0 {
                for i in 0..<count where abs(Int(want[i]) - Int(got[i])) > 2 {
                    throw Failure("step \(line), scale \(scale), byte \(i), expected \(want[i]), got \(got[i])")
                }
            }
            if scale == 2, let save {
                let png = try require(actual.makeImage()?.screenshotPNG(), "window PNG")
                try require(ScreenshotFile.rasterOnlyPNG(png), "raster").write(to: album.appendingPathComponent(save + ".png"))
            }
        }

        let (left, right) = try open()
        let exposed = CGPoint(x: 580, y: 160)
        let overlap = CGPoint(x: 440, y: 260)
        let other = CGPoint(x: 40, y: 160)
        try move(left, exposed)
        try render(left, hover: leftPart, save: "hover")
        try render(right)
        try move(right, other)
        try render(left)
        try render(right, hover: rightPart)
        try move(left, exposed)
        try toggle(left, exposed)
        try move(left, exposed)
        try render(left, selected: [leftPart])
        try move(left, overlap)
        try render(left, selected: [leftPart], hover: front, save: "candidate")
        try move(left, CGPoint(x: 250, y: 240))
        try render(left, selected: [leftPart])
        try move(right, other)
        try render(right)
        try render(left, selected: [leftPart])
        try toggle(left, overlap)
        try render(left, selected: [leftPart, front], save: "selected")
        try toggle(left, overlap)
        try render(left, selected: [leftPart], hover: front)
        let stalePanel = try require(left.window, "original panel")
        let lateMove = try event(.mouseMoved, left, exposed)
        try key(53, in: left)
        let (fresh, _) = try open()
        flags = []
        withExtendedLifetime(stalePanel) { left.mouseMoved(with: lateMove) }
        try render(fresh)
        try move(fresh, overlap)
        try render(fresh, hover: front)
        try move(fresh, CGPoint(x: 10, y: 10))
        try render(fresh)
        try key(53, in: fresh)
        try check(controller.fixtureClosed)
        print("PASS window hover, clipped displays, Shift union, blockers, stale callbacks and complete frames", scale)
    }
}
