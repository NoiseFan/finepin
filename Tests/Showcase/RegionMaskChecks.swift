import AppKit

// The restore fixture owns the hidden panels, pasteboard and teardown. Use
// the production controller for all pointer events and for the final copy.
extension RestoreSelectionSmoke {
    static func checkRegionMask(_ controller: RegionCaptureController, album: URL) throws {
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        for scale: CGFloat in [1, 1.5, 2] {
            let frame = CGRect(x: 0, y: 0, width: 640, height: 480)
            let width = Int(frame.width * scale), height = Int(frame.height * scale)
            let space = try require(CGColorSpace(name: CGColorSpace.sRGB), "sRGB")
            func bitmap() throws -> CGContext {
                try require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "mask bitmap")
            }
            let source = try bitmap()
            let colors = [0x83B9EF, 0x8FD4C3, 0xF6C275, 0xED8D82, 0xB3A9EF, 0xF8E9C0, 0x80C4D9, 0xCFDA8A]
            for (index, rgb) in colors.enumerated() {
                source.setFillColor(ShapeStyle(rgb: rgb).color)
                source.fill(CGRect(x: index % 4 * width / 4, y: index / 4 * height / 2,
                                   width: width / 4, height: height / 2))
            }
            let image = try require(source.makeImage(), "reference swatches")
            let original = try require(image.screenshotPNG(), "source PNG")
            try checkWindowMask(controller, scale: scale, album: album)
            func open() throws -> SelectionOverlayView {
                try check(controller.fixtureClosed)
                controller.presentSelection(for: [.init(frame: frame, scale: scale, id: 42, image: image)], regionOnly: true)
                let view = try require(controller.fixtureOverlay, "hidden region panel")
                try check(view.selection == nil && view.windowSelectionMode && view.window?.isVisible == false)
                return view
            }
            let c = try bitmap()
            c.scaleBy(x: scale, y: scale)
            let raw = try require(c.data, "RGBA").assumingMemoryBound(to: UInt8.self)
            func pixel(_ x: Int, _ y: Int, _ channel: Int) -> Int {
                Int(raw[(height - y - 1) * c.bytesPerRow + x * 4 + channel])
            }
            func send(_ type: NSEvent.EventType, _ view: SelectionOverlayView, _ point: CGPoint) throws {
                let window = try require(view.window, "event target")
                let event = try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                           timestamp: 0, windowNumber: window.windowNumber,
                                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1), "mouse")
                switch type {
                case .leftMouseDown: view.mouseDown(with: event)
                case .leftMouseDragged: view.mouseDragged(with: event)
                case .leftMouseUp: view.mouseUp(with: event)
                case .mouseMoved: view.mouseMoved(with: event)
                default: throw Failure("unsupported mouse type")
                }
            }
            func render(_ view: SelectionOverlayView, _ rect: CGRect?, save: String? = nil) throws -> Data {
                let outside: CGFloat = 0.4
                try check(view.selection == rect, "expected region \(String(describing: rect)), got \(String(describing: view.selection))")
                // Omit the shortcut legend and lens from the pixel oracle. Reuse
                // the same bitmap so partial redraws and stale borders are visible.
                view.showsWaitingHint = false
                view.setMagnifierVisible(false)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
                view.draw(view.bounds)
                NSGraphicsContext.restoreGraphicsState()
                // All swatches are flat. Checking every pixel in each 5 x 5
                // sample is stricter than checking the median alone.
                for y in stride(from: 10, to: 480, by: 20) {
                    for x in stride(from: 10, to: 640, by: 20) {
                        let point = CGPoint(x: x, y: y)
                        if let rect, rect.insetBy(dx: -6, dy: -6).contains(point),
                           !rect.insetBy(dx: 6, dy: 6).contains(point) { continue }
                        let rgb = colors[y / 240 * 4 + x / 160]
                        let factor: CGFloat = rect?.contains(point) == true ? 1 : outside
                        let sx = Int(point.x * scale), sy = Int(point.y * scale)
                        for channel in 0..<3 {
                            let expected = Int((CGFloat((rgb >> (16 - 8 * channel)) & 255) * factor).rounded())
                            for row in (sy - 2)...(sy + 2) {
                                for col in (sx - 2)...(sx + 2) {
                                    let actual = pixel(col, row, channel)
                                    if abs(actual - expected) > 4 {
                                        throw Failure("scale \(scale), (\(col),\(row)) channel \(channel) expected \(expected), got \(actual)")
                                    }
                                }
                            }
                        }
                    }
                }
                if let rect {
                    // Probe perpendicular to all four straight edges, including
                    // the very first pixel beyond each side. A centered 1 pt
                    // blue stroke covers scale/2 of each adjacent pixel.
                    let blue = [0, 119, 246]
                    for vertical in [true, false] {
                        for maximum in [true, false] {
                            let edge = vertical ? (maximum ? rect.maxX : rect.minX) : (maximum ? rect.maxY : rect.minY)
                            let anchor = Int((edge * scale).rounded())
                            let middle = Int(((vertical ? rect.midY : rect.midX) * scale).rounded())
                            for offset in -4...3 {
                                let x = vertical ? anchor + offset : middle
                                let y = vertical ? middle : anchor + offset
                                guard (0..<width).contains(x), (0..<height).contains(y) else { continue }
                                let rgb = colors[(y * 2 / height) * 4 + x * 4 / width]
                                let inside = maximum ? offset < 0 : offset >= 0
                                let coverage: CGFloat = (-1...0).contains(offset) ? scale / 2 : 0
                                for ch in 0..<3 {
                                    let base = CGFloat((rgb >> (16 - 8 * ch)) & 255) * (inside ? 1 : outside)
                                    let value = Int((base * (1 - coverage) + CGFloat(blue[ch]) * coverage).rounded())
                                    let actual = pixel(x, y, ch)
                                    try check(abs(value - actual) <= 4, "edge (\(x),\(y)) expected \(value), got \(actual)")
                                }
                            }
                        }
                    }
                }
                let result = try require(c.makeImage()?.screenshotPNG(), "rendered region PNG")
                if scale == 2, let save {
                    try require(ScreenshotFile.rasterOnlyPNG(result), "raster").write(to: album.appendingPathComponent(save + ".png"))
                }
                return result
            }

            let sizing = try open()
            try drag(sizing, from: CGPoint(x: 470, y: 330), to: CGPoint(x: 169.75, y: 149.75))
            let initial = CGRect(x: 170, y: 150, width: 300, height: 180)
            try check(sizing.selection == initial, "reverse drag expected \(initial), got \(String(describing: sizing.selection))")
            let sizeControl = try require(sizing.subviews.compactMap { $0 as? SelectionSizeControl }.first, "size control")
            let fields = sizeControl.subviews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
            sizeControl.toggleLock()
            let side = CGPoint(x: 470, y: 240)
            let end = CGPoint(x: 471.25, y: side.y)
            try send(.leftMouseDown, sizing, side)
            try send(.leftMouseDragged, sizing, end)
            let preview = try require(sizing.selection, "resize preview")
            try check(abs(preview.width - 301.25) < 1e-9, "resize preview lost precision: \(preview)")
            if scale == 2 { try sample(sizing, named: "size-dragging", in: album) }
            try send(.leftMouseUp, sizing, end)
            let expected = CGRect(x: 170, y: 150 - (0.5 * scale).rounded(.toNearestOrEven) / scale, width: 301, height: 181)
            try check(sizing.selection == expected, "expected \(expected), got \(String(describing: sizing.selection))")
            try check(fields.map(\.stringValue) == [String(Int(expected.width)), String(Int(expected.height))])
            if scale == 1 {
                for _ in 0..<4 {
                    try drag(sizing, from: CGPoint(x: 471, y: 240), to: side)
                    try check(sizing.selection == initial, "resize drift: \(String(describing: sizing.selection))")
                    try drag(sizing, from: side, to: end)
                    try check(sizing.selection == expected)
                }
            }
            if scale == 2 { try sample(sizing, named: "size-released", in: album) }
            let stored = try require(sizing.selectedPixels, "committed pixels")
            let extent = CGSize(width: ceil(301 * scale), height: ceil(181 * scale))
            try check(stored.size == extent, "unexpected crop: \(stored)")
            try click("output.copy", in: sizing)
            let copied = try require(board.data(forType: .png), "rounded copy")
            let bitmap = try require(NSBitmapImageRep(data: copied), "rounded PNG")
            try check(bitmap.pixelsWide == Int(extent.width) && bitmap.pixelsHigh == Int(extent.height),
                      "scale \(scale) decoded \(bitmap.pixelsWide)x\(bitmap.pixelsHigh)")
            let restored = try open()
            try key(15, in: restored)
            let replay = try require(restored.selection, "rounded R")
            try check(restored.selectedPixels == stored && replay.size == expected.size
                      && abs(replay.minY - expected.minY) < 1e-9 && replay.minX == expected.minX,
                      "rounded R at \(scale)x: \(replay)")
            try key(53, in: restored)
            print("PASS rounded reverse drag, locked side, fields, private PNG and R", scale, expected, stored)

            if scale == 1 || scale == 1.5 {
                let split = try open()
                let left: CGFloat = scale == 1 ? 100 : 133 / scale
                try drag(split, from: CGPoint(x: left, y: 100), to: CGPoint(x: left + 100, y: 200))
                let locked = scale == 1
                if locked {
                    let control = try require(split.subviews.compactMap { $0 as? SelectionSizeControl }.first, "lock")
                    control.toggleLock()
                }
                for delta: CGFloat in [1, 1, -2, -1, -1, 2] {
                    let rect = try require(split.selection, "stepped resize")
                    let start = CGPoint(x: locked ? rect.maxX : rect.minX, y: rect.midY)
                    try drag(split, from: start, to: CGPoint(x: start.x + delta, y: start.y))
                    let side = rect.width + (locked ? delta : -delta)
                    let length = ceil(side * scale)
                    let expectedCrop = locked
                        ? CGRect(x: 100, y: 330 - ceil(side / 2), width: side, height: side)
                        : CGRect(x: 283 - length, y: 420, width: length, height: 150)
                    try check(split.selectedPixels == expectedCrop,
                              "stepped resize at \(scale)x expected \(expectedCrop), got \(String(describing: split.selectedPixels))")
                }
                try key(53, in: split)
                print("PASS consecutive one-point drags and reverse, exact edge and midpoint", scale)
            }

            let view = try open()
            let waiting = try render(view, nil)
            let window = CGRect(x: 120, y: 120, width: 240, height: 200)
            view.hoveredWindowRect = window
            let start = CGPoint(x: 320, y: 240)
            try send(.leftMouseDown, view, start)
            for x in [560, 80] {
                for y in [100, 380] {
                    let end = CGPoint(x: x, y: y)
                    let rect = CGRect(x: min(x, 320), y: min(y, 240), width: 240, height: 140)
                    try send(.leftMouseDragged, view, end)
                    try check(view.hoveredWindowRect == nil && !view.showsRegionToolbar)
                    let first = try render(view, rect, save: x == 80 && y == 380 ? "dragging" : nil)
                    for empty in [CGPoint(x: start.x, y: end.y), CGPoint(x: end.x, y: start.y)] {
                        try send(.leftMouseDragged, view, empty)
                        try check(try render(view, nil) == waiting, "zero extent retained old selection")
                        try send(.leftMouseDragged, view, end)
                        try check(try render(view, rect) == first, "repeated drag accumulated tint")
                    }
                }
            }
            // Mouse-up can change the final pointer position.
            try send(.leftMouseDragged, view, .init(x: 60, y: 400))
            try send(.leftMouseUp, view, .init(x: 80, y: 380))
            try check(view.showsRegionToolbar)
            let originalRect = CGRect(x: 80, y: 240, width: 240, height: 140)
            let committed = try render(view, originalRect)
            try send(.mouseMoved, view, .init(x: 500, y: 220))
            try check(try render(view, originalRect) == committed)
            try send(.leftMouseDown, view, .init(x: 200, y: 300))
            try send(.leftMouseDragged, view, .init(x: 300, y: 220))
            _ = try render(view, originalRect.offsetBy(dx: 100, dy: -80), save: "moving")
            try send(.leftMouseUp, view, .init(x: 200, y: 300))
            try check(try render(view, originalRect) == committed, "moving back left a stale frame")
            try drag(view, from: .init(x: 80, y: 310), to: .init(x: 0, y: 310))
            _ = try render(view, CGRect(x: 0, y: 240, width: 320, height: 140))
            try drag(view, from: .init(x: 0, y: 310), to: .init(x: 140, y: 310))
            _ = try render(view, CGRect(x: 140, y: 240, width: 180, height: 140))
            try key(53, in: view)
            try check(controller.fixtureClosed && view.window?.isVisible != true)
            let next = try open()
            try check(try render(next, nil) == waiting)
            try drag(next, from: .init(x: 100, y: 100), to: .init(x: 540, y: 380))
            let crop = CGRect(x: 100, y: 100, width: 440, height: 280)
            _ = try render(next, crop, save: "confirmed")
            try check(image.screenshotPNG() == original)
            try check(next.selectedPixels == CGRect(x: 100 * scale, y: 100 * scale,
                                                    width: 440 * scale, height: 280 * scale))
            try click("output.copy", in: next)
            let bytes = try require(board.data(forType: .png), "copied PNG")
            let decoded = try require(NSBitmapImageRep(data: bytes), "copied pixels")
            try check(decoded.pixelsWide == Int(crop.width * scale) && decoded.pixelsHigh == Int(crop.height * scale))
            try check(decoded.bitsPerSample == 8 && decoded.samplesPerPixel == 4 && controller.fixtureClosed)
            var sample = [Int](repeating: 0, count: 4)
            for y in [0, decoded.pixelsHigh - 1] {
                for x in [0, decoded.pixelsWide - 1] {
                    decoded.getPixel(&sample, atX: x, y: y)
                    let rgb = colors[(y == 0 ? 4 : 0) + (x == 0 ? 0 : 3)]
                    try check(sample == [rgb >> 16, rgb >> 8 & 255, rgb & 255, 255], "mask or border leaked into output")
                }
            }
            print("PASS region mask, window transitions, 1 pt borders, four directions, zero extents, move, resize, Escape, reopen and private copy", scale)
            let annotated = try open()
            try drag(annotated, from: crop.origin, to: CGPoint(x: crop.maxX, y: crop.maxY))
            try click("tool.regionHighlight", in: annotated)
            annotated.layout()
            let canvas = try require(annotated.canvas, "region canvas")
            canvas.setStyle(ShapeStyle(width: 0))
            func event(_ kind: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
                let host = try require(annotated.window, "region window")
                let location = canvas.convert(CGPoint(x: x, y: canvas.bounds.height - y), to: nil)
                return try require(NSEvent.mouseEvent(with: kind, location: location, modifierFlags: [], timestamp: 0,
                                                      windowNumber: host.windowNumber, context: nil, eventNumber: 0,
                                                      clickCount: 1, pressure: 1), "canvas event")
            }
            canvas.mouseDown(with: try event(.leftMouseDown, 40, 30))
            canvas.mouseDragged(with: try event(.leftMouseDragged, 200, 170))
            canvas.mouseUp(with: try event(.leftMouseUp, 200, 170))
            try check(canvas.document?.markup.selectedHighlight?.style.width == 0)
            try click("output.copy", in: annotated)
            let output = try require(board.data(forType: .png), "highlight copy")
            let pixels = try require(NSBitmapImageRep(data: output), "highlight pixels")
            try check(controller.fixtureClosed && pixels.pixelsWide == decoded.pixelsWide && pixels.pixelsHigh == decoded.pixelsHigh)
            try check(pixels.samplesPerPixel == 4 && pixels.bitsPerSample == 8)
            var actual = [Int](repeating: 0, count: 4)
            for y in 0..<pixels.pixelsHigh {
                for x in 0..<pixels.pixelsWide {
                    decoded.getPixel(&sample, atX: x, y: y)
                    pixels.getPixel(&actual, atX: x, y: y)
                    let lit = (Int(40 * scale)..<Int(200 * scale)).contains(x)
                        && (Int(30 * scale)..<Int(170 * scale)).contains(y)
                    for channel in 0..<3 {
                        let expected = lit ? sample[channel] : Int((Double(sample[channel]) * 0.4).rounded())
                        try check(abs(actual[channel] - expected) <= 1, "highlight copy mismatch \(x),\(y) \(channel)")
                    }
                }
            }
            print("PASS zero-width region highlight private Copy matches independently cropped pixels", scale)
        }
    }
}
