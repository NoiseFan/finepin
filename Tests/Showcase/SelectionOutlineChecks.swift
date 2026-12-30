import AppKit
import ImageIO

extension ScrollRegionSmoke {
    static func verifyRings(_ canvas: EditorCanvas, scale: Int) {
        let width = 300 * scale, height = 180 * scale
        func render(_ target: EditorCanvas) -> CGContext {
            let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            target.draw(target.bounds)
            return c
        }
        let original = canvas.document!
        defer { canvas.document = original }
        let reference = EditorCanvas(frame: canvas.bounds)
        reference.embedded = true
        var count = 0
        // Mirror each marker into all four corners, including clipped rims and subpixel centers.
        for (dx, dy) in [(15.0, 1.0), (1, 15), (25, 1), (1, 25), (5, 5), (1, -4), (-4, 1), (27, 4), (0.5, 5.5)] {
            canvas.document = original
            canvas.document!.append(CGRect(x: 2 * dx, y: 2 * dy, width: 600 - 4 * dx, height: 360 - 4 * dy))
            precondition(canvas.document!.markup.selected != nil)
            reference.document = canvas.document
            let expected = render(reference), actual = render(canvas)
            for cornerX in [dx, 300 - dx] {
                for cornerY in [dy, 180 - dy] {
                    let cx = cornerX * Double(scale), cy = cornerY * Double(scale)
                    let radius = Double(6 * scale) + 0.71
                    var rim = 0
                    for row in max(0, Int(cy - radius)) ..< min(height, Int(ceil(cy + radius))) {
                        for column in max(0, Int(cx - radius)) ..< min(width, Int(ceil(cx + radius))) {
                            guard hypot(Double(column) + 0.5 - cx, Double(row) + 0.5 - cy) <= radius else { continue }
                            let offset = (row * width + column) * 4
                            let target = expected.data!.load(fromByteOffset: offset, as: UInt32.self)
                            guard target != 0 else { continue }
                            let value = actual.data!.load(fromByteOffset: offset, as: UInt32.self)
                            precondition(value == target, "Ring occluded at \(scale)x, \(dx),\(dy) -> \(column),\(row)")
                            if target != UInt32.max { rim += 1 }
                            count += 1
                        }
                    }
                    precondition(rim > 0)
                }
            }
            canvas.document!.markup.selected = nil
            let unselected = render(canvas)
            for x in [scale, 15 * scale, 24 * scale] {
                for channel in 0..<4 {
                    let byte = unselected.data!.load(fromByteOffset: 4 * x + channel, as: UInt8.self)
                    precondition(byte == [0, 119, 246, 255][channel])
                }
            }
        }
        canvas.document = original
        let empty = render(canvas)
        canvas.document!.append(CGRect(x: 2, y: -8, width: 44, height: 4))
        let hidden = canvas.document!.markup.marks.last!
        precondition(hidden.hiddenByCrop(canvas.document!.size) && canvas.document!.markup.selected == nil)
        canvas.document!.markup.selected = 0
        precondition(canvas.document!.markup.selected == nil)
        let hiddenLayer = render(canvas)
        precondition(memcmp(hiddenLayer.data!, empty.data!, width * height * 4) == 0)
        print("PASS \(scale)x fully cropped thin rectangle leaves all corner pixels unchanged")
        print("PASS \(scale)x 36 full/partial rings: \(count) pixels match a detached annotation canvas")
    }

    static func verifyTinySelection(_ h: Harness) {
        h.select(CGRect(x: 310, y: 230, width: 12, height: 8))
        let tool = h.primary.subviews.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "tool.rectangle" }!
        tool.performClick(nil)
        h.layout()
        let canvas = h.view.canvas!
        canvas.document!.append(CGRect(x: 8, y: 6, width: 10, height: 6))
        let reference = EditorCanvas(frame: canvas.bounds)
        reference.embedded = true
        reference.document = canvas.document
        for scale in [1, 2] {
            func render(_ target: EditorCanvas) -> Data {
                let c = CGContext(data: nil, width: 12 * scale, height: 8 * scale, bitsPerComponent: 8,
                                  bytesPerRow: 48 * scale, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                c.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                NSGraphicsContext.saveGraphicsState()
                defer { NSGraphicsContext.restoreGraphicsState() }
                NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
                target.draw(target.bounds)
                return Data(bytes: c.data!, count: c.bytesPerRow * c.height)
            }
            canvas.document = reference.document
            let marked = render(canvas)
            precondition(marked == render(reference))
            canvas.document!.markup.selected = nil
            precondition(render(canvas) != marked && render(canvas) != render(reference))
            print("PASS \(scale)x eight overlapping rings on 12 x 8 pt: \(marked.count / 4) pixels exact")
        }
    }

    static func overlayImage(_ h: Harness, scale: Int) -> CGImage {
        h.layout()
        let c = CGContext(data: nil, width: 960 * scale, height: 600 * scale, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        h.view.draw(screen)
        if let canvas = h.view.canvas, !canvas.isHidden {
            c.clip(to: canvas.frame)
            c.translateBy(x: canvas.frame.minX, y: canvas.frame.minY)
            canvas.draw(canvas.bounds)
        }
        return c.makeImage()!
    }

    static func color(_ image: CGImage, at point: CGPoint, scale: Int) -> [UInt8] {
        let x = Int(point.x * CGFloat(scale)), y = Int(point.y * CGFloat(scale))
        let pixels = image.dataProvider!.data!
        let p = CFDataGetBytePtr(pixels)! + (image.height - y - 1) * image.bytesPerRow + x * 4
        return [p[0], p[1], p[2], p[3]]
    }

    static func checkSelectionOutline(_ directory: URL) throws {
        let h = Harness(directory)
        let view = h.view
        let rect = CGRect(x: 310, y: 230, width: 300, height: 180)
        h.select(rect)
        let crop = view.selectedPixels!
        let original = view.image.cropping(to: crop)!
        let originalPNG = ScreenshotFile.rasterOnlyPNG(original.screenshotPNG()!)!
        view.onAdjustSelection = { [unowned view] next, update in
            precondition(update == .adjustmentPreview)
            view.selection = next
            view.selectedPixels = SelectionSize.pixels(for: next, in: screen, image: signature.pixels)
        }
        func mouse(_ type: NSEvent.EventType, at point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func drag(_ start: CGPoint, expected: CGRect) {
            precondition(view.hitTest(start) === view)
            view.mouseDown(with: mouse(.leftMouseDown, at: start))
            precondition(view.adjustingSelection)
            let end = CGPoint(x: start.x + 4, y: start.y + 8)
            view.mouseDragged(with: mouse(.leftMouseDragged, at: end))
            precondition(view.selection == expected)
            view.keyDown(with: key(53))
            precondition(!view.adjustingSelection && view.selection == rect && view.selectedPixels == crop)
        }
        for point in RectangleHandle.allCases.map({ $0.point(in: rect) }) {
            let x = point.x == rect.minX ? 4.0 : 0
            let y = point.y == rect.minY ? 8.0 : 0
            drag(point, expected: CGRect(x: rect.minX + x, y: rect.minY + y,
                                         width: rect.width - x + (point.x == rect.maxX ? 4 : 0),
                                         height: rect.height - y + (point.y == rect.maxY ? 8 : 0)))
        }
        let middle = CGPoint(x: rect.midX, y: rect.midY)
        drag(middle, expected: rect.offsetBy(dx: 4, dy: 8))
        let tool = h.primary.subviews.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "tool.rectangle" }!
        tool.performClick(nil)
        h.layout()
        let canvas = view.canvas!
        precondition(canvas.window == nil && canvas.toolActive && view.hitTest(middle) === canvas)
        precondition(view.hitTest(rect.origin) === view)
        canvas.mouseDown(with: mouse(.leftMouseDown, at: middle))
        precondition(canvas.drawing && !view.adjustingSelection)
        canvas.keyDown(with: key(53))
        precondition(!canvas.drawing && view.selection == rect)
        precondition(ScreenshotFile.rasterOnlyPNG(canvas.document!.outputPNG()!) == originalPNG)
        for scale in [1, 2] { verifyRings(canvas, scale: scale) }

        // Check both a direct overlap and a handle farther along the arm.
        canvas.document!.append(CGRect(x: 2, y: 260, width: 28, height: 98))
        let near = CGPoint(x: rect.minX + 1, y: rect.minY + 1)
        precondition(view.hitTest(near) === canvas)
        precondition(view.hitTest(CGPoint(x: rect.midX, y: rect.minY + 1)) === view)
        canvas.document!.append(CGRect(x: 30, y: 286, width: 150, height: 72))
        let arm = CGPoint(x: rect.minX + 15, y: rect.minY + 1)
        precondition(view.hitTest(arm) === canvas)
        for scale in [1, 2] {
            let image = overlayImage(h, scale: scale)
            let marker = color(image, at: arm, scale: scale)
            precondition(marker == [255, 255, 255, 255], "Obscured annotation at \(scale)x: \(marker)")
            let other = CGPoint(x: rect.maxX - 15, y: rect.minY + 1)
            precondition(color(image, at: other, scale: scale) == [0, 119, 246, 255])
        }
        let source = try EditorSource(sessionID: UUID(), image: view.image, selection: crop,
                                      markup: canvas.document!.markup, scale: view.pixelScale)
        let transfer = try source.handoff(sourceDismissed: true, destinationFocused: true)
        let editor = try EditorDocument(source: source, accepted: transfer)
        let marked = ScreenshotFile.rasterOnlyPNG(canvas.document!.outputPNG()!)!
        var clean = canvas.document!
        clean.markup.selected = nil
        precondition(marked != originalPNG && marked == ScreenshotFile.rasterOnlyPNG(clean.outputPNG()!))
        precondition(marked == ScreenshotFile.rasterOnlyPNG(editor.outputPNG()!))
        precondition(view.selectedPixels == crop && crop.size == CGSize(width: 600, height: 360))
        verifyTinySelection(h)
        print("PASS eight directions, move, Escape, active canvas, annotation priority and clean editor handoff")
    }
}
