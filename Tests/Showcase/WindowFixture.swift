import AppKit

// Allow failures to unwind scoped resources and reach the fixture's error
// handler. No failed expectation should terminate an AppKit process abruptly.
struct WindowFixtureFailure: Error {
    let file: String
    let line: Int
    let reason: String

    init(_ reason: String, file: String = #fileID, line: Int = #line) {
        self.file = file
        self.line = line
        self.reason = reason
    }
}

func check(_ condition: Bool, _ reason: @autoclosure () -> String = "expected true",
           file: String = #fileID, line: Int = #line) throws {
    if !condition { throw WindowFixtureFailure("\(reason()), actual false", file: file, line: line) }
}

func require<T>(_ value: T?, _ reason: String = "missing value",
                file: String = #fileID, line: Int = #line) throws -> T {
    guard let value else { throw WindowFixtureFailure("\(reason), actual nil", file: file, line: line) }
    return value
}

func checkEqual<T: Equatable>(_ actual: T, _ expected: T, file: String = #fileID, line: Int = #line) throws {
    guard actual == expected else {
        throw WindowFixtureFailure("actual \(actual), expected \(expected)", file: file, line: line)
    }
}

enum WindowFixture {
    static func bitmap(width: Int, height: Int) throws -> CGContext {
        let space = try require(CGColorSpace(name: CGColorSpace.sRGB))
        return try require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    // Synthetic overlapping windows, shadows, white surround and color
    // gradients. The fixture never accepts a screenshot or a desktop URL.
    static func image(group: Bool) throws -> CGImage {
        let context = try bitmap(width: 2560, height: 1600)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 2560, height: 1600))
        func window(_ rect: CGRect, _ colors: [CGColor]) throws {
            let gradient = try require(CGGradient(colorsSpace: context.colorSpace, colors: colors as CFArray, locations: nil))
            let path = CGPath(roundedRect: rect, cornerWidth: 24, cornerHeight: 24, transform: nil)
            context.saveGState()
            defer { context.restoreGState() }
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -12), blur: 42)
            context.addPath(path)
            context.fillPath()
            context.restoreGState()
            context.addPath(path)
            context.clip()
            context.drawLinearGradient(gradient, start: rect.origin, end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])
            context.setFillColor(gray: 0.12, alpha: 1)
            context.fill(CGRect(x: rect.minX, y: rect.maxY - 76, width: rect.width, height: 76))
            for (index, color) in [0xFF605C, 0xFFBD44, 0x00CA4E].enumerated() {
                context.setFillColor(ShapeStyle(rgb: color).color)
                let offset = CGFloat(index) * 38
                context.fillEllipse(in: CGRect(x: rect.minX + 28 + offset, y: rect.maxY - 50, width: 24, height: 24))
            }
        }
        func color(_ rgb: Int) -> CGColor { ShapeStyle(rgb: rgb).color }
        try window(CGRect(x: 64, y: 320, width: 2112, height: 1216), [color(0x163550), color(0x228183), color(0x9AE6D5)])
        context.setStrokeColor(gray: 1, alpha: 0.22)
        context.setLineWidth(2)
        for y in stride(from: 500, through: 1300, by: 160) {
            context.strokeLineSegments(between: [CGPoint(x: 150, y: y), CGPoint(x: 2090, y: y)])
        }
        context.setStrokeColor(gray: 1, alpha: 0.92)
        context.setLineWidth(10)
        context.setLineJoin(.round)
        for (i, y) in [580, 645, 590, 710, 790, 705, 825, 1040, 963, 1122, 910, 1160, 1210, 1150].enumerated() {
            let point = CGPoint(x: 150 + i * 145, y: y)
            if i == 0 { context.move(to: point) } else { context.addLine(to: point) }
        }
        context.strokePath()
        if !group {
            let full = try require(context.makeImage())
            return try require(full.cropping(to: CGRect(x: 0, y: 0, width: 2240, height: 1344)))
        }
        try window(CGRect(x: 1320, y: 80, width: 1176, height: 1160), [color(0x493C79), color(0xAB5286), color(0xFFBE89)])
        context.setFillColor(gray: 1, alpha: 0.8)
        for (i, height) in [330, 455, 402, 233, 600, 520, 705, 650, 835].enumerated() {
            context.fill(CGRect(x: 1430 + i * 110, y: 190, width: 76, height: height))
        }
        return try require(context.makeImage())
    }
}

@MainActor
extension WindowFixture {
    static func event(_ type: NSEvent.EventType, at point: CGPoint,
                      flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    static func draw(_ canvas: EditorCanvas, from start: CGPoint, to end: CGPoint,
                     cancel: Bool = false, square: Bool = false) throws {
        let viewport = try require(canvas.viewport)
        func point(_ pixel: CGPoint) -> CGPoint {
            let p = CGPoint(x: viewport.frame.minX + pixel.x * viewport.scale,
                            y: viewport.frame.maxY - pixel.y * viewport.scale)
            return canvas.convert(p, to: nil)
        }
        canvas.mouseDown(with: try event(.leftMouseDown, at: point(start)))
        canvas.mouseDragged(with: try event(.leftMouseDragged, at: point(end)))
        if square { canvas.flagsChanged(with: try WindowActionsHost.key(56, .shift)) }
        if cancel { canvas.keyDown(with: try WindowActionsHost.key(53)) }
        canvas.mouseUp(with: try event(.leftMouseUp, at: point(end), flags: square ? .shift : []))
        try check(!canvas.drawing)
    }

    /// Project the fixture's two local drag points directly into the saved
    /// bitmap. Do not use the canvas viewport or its rendered output as an oracle.
    static func verifySavedRectangle(_ png: Data, preview: CGSize) throws {
        let bitmap = try require(NSBitmapImageRep(data: png))
        try checkEqual(bitmap.pixelsWide, 2560)
        try checkEqual(bitmap.pixelsHigh, 1600)
        try check(bitmap.bitsPerSample == 8 && bitmap.samplesPerPixel == 4)
        try check(preview.width.isFinite && preview.height.isFinite && preview.width > 306 && preview.height > 345)
        let left = Int(96 * 2560 / preview.width)
        let right = Int(306 * 2560 / preview.width)
        let top = 1599 - Int(345 * 1600 / preview.height)
        let bottom = 1599 - Int(190 * 1600 / preview.height)
        try check(left > 8 && right < 2552 && top > 8 && bottom < 1592 && right - left > 20 && bottom - top > 20)
        let yellow = [255, 214, 75, 255]
        var pixel = [Int](repeating: 0, count: 4)
        func sample(_ x: Int, _ y: Int, onEdge: Bool) throws {
            bitmap.getPixel(&pixel, atX: x, y: y)
            try check((pixel == yellow) == onEdge, "pixel (\(x), \(y)) expected yellow=\(onEdge), actual \(pixel)")
        }
        // The selected preset is 11 original pixels wide. Test both sides
        // of every stroke away from antialiasing and the corner joins.
        for offset in [-8, -4, 0, 4, 8] {
            for x in (left + 10)..<(right - 10) {
                try sample(x, top + offset, onEdge: abs(offset) <= 4)
                try sample(x, bottom + offset, onEdge: abs(offset) <= 4)
            }
            for y in (top + 10)..<(bottom - 10) {
                try sample(left + offset, y, onEdge: abs(offset) <= 4)
                try sample(right + offset, y, onEdge: abs(offset) <= 4)
            }
        }
        print("PASS 2560x1600 saved PNG rectangle x=\(left)...\(right) y=\(top)...\(bottom)")
    }

    /// Render the controller's own hidden panel content into an offscreen bitmap.
    static func savePreview(_ actions: WindowActionsView, in directory: URL,
                            tool: ShotToolbarTool = .rectangle, name: String = "window.png") throws {
        let window = try require(actions.window)
        try check(!window.isVisible && window.contentView === actions)
        actions.layoutSubtreeIfNeeded()
        let size = actions.bounds.size
        try checkEqual(size, CGSize(width: 960, height: 740))
        let bitmap = try require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1920, pixelsHigh: 1480,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                 isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 32))
        bitmap.size = size
        let context = try require(NSGraphicsContext(bitmapImageRep: bitmap))
        actions.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            actions.displayIgnoringOpacity(actions.bounds, in: context)
        }
        let toolbar = try require(actions.subviews.compactMap { $0 as? ShotToolbar }.first)
        let palette = try require(actions.subviews.compactMap { $0 as? ShapeStyleControls }.first)
        let anchor = toolbar.frame.minX + (try require(toolbar.centerX(for: tool)))
        try check(!palette.isHidden && actions.bounds.contains(palette.frame))
        try checkEqual(palette.frame.size, CGSize(width: 160, height: 52))
        try checkEqual(palette.frame.minX + 25, anchor)
        try checkEqual(palette.frame.maxY + 7, toolbar.frame.minY)
        try check(!actions.canvas.frame.intersects(toolbar.frame))
        let x = Int(2 * (toolbar.frame.minX + 12))
        let y = bitmap.pixelsHigh - Int(2 * toolbar.frame.midY)
        try check((0..<bitmap.pixelsWide).contains(x) && (0..<bitmap.pixelsHigh).contains(y))
        try check(bitmap.colorAt(x: x, y: y)?.alphaComponent == 1, "toolbar missing from preview")
        let png = try require(bitmap.representation(using: .png, properties: [:]))
        try require(ScreenshotFile.rasterOnlyPNG(png)).write(to: directory.appendingPathComponent(name))
    }
}
