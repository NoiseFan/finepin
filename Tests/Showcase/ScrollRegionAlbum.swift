import AppKit

extension ScrollRegionSmoke {
    // Each example is rendered from the same synthetic document. Feed the
    // actual matcher successive crops of it and draw the resulting overlay.
    private static let viewport = CGRect(x: 126, y: 104, width: 560, height: 392)
    private static let pageHeight = 968

    private static func bitmap(_ width: Int, _ height: Int) -> CGContext {
        let c = CGContext(data: nil, width: width * 2, height: height * 2, bitsPerComponent: 8,
                          bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: 2, y: 2)
        return c
    }

    private static func journal() -> CGImage {
        let c = bitmap(560, pageHeight)
        c.setFillColor(red: 0.995, green: 0.98, blue: 0.94, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 560, height: pageHeight))
        c.draw(LakeScene(night: false, scale: 1).draw(), in: CGRect(x: 0, y: 618, width: 560, height: 350))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }
        func label(_ text: String, x: CGFloat, y: CGFloat, font: NSFont, color: NSColor) {
            (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: color])
        }
        let ink = NSColor(srgbRed: 0.13, green: 0.18, blue: 0.27, alpha: 1)
        let green = NSColor(srgbRed: 0.1, green: 0.4, blue: 0.36, alpha: 1)
        label("FIELD NOTES    /    01", x: 32, y: 693, font: .monospacedSystemFont(ofSize: 12, weight: .bold), color: .white)
        label("Along the lake", x: 30, y: 640, font: .systemFont(ofSize: 36, weight: .bold), color: .white)
        let names = ["Fern Hollow", "Pine Inlet", "The Narrows", "Cedar Grove", "Heron Point", "Mossy Cove",
                     "Silver Falls", "Juniper Bluff", "West Ridge", "Sunset Bay"]
        for (index, name) in names.enumerated() {
            let y = CGFloat(578 - index * 60)
            let km = 0.6 + Double(index) * 1.3
            label(String(format: "%02d", index + 1), x: 32, y: y + 2,
                  font: .monospacedDigitSystemFont(ofSize: 14, weight: .bold), color: green)
            label(name, x: 78, y: y, font: .systemFont(ofSize: 18, weight: .semibold), color: ink)
            for bar in 0..<30 {
                let level = CGFloat(2 + (index * 19 + bar * 23 + index * bar) % 21)
                c.setFillColor(red: 0.22, green: 0.55, blue: 0.48, alpha: 0.75)
                c.fill(CGRect(x: 290 + CGFloat(bar) * 4, y: y + 1, width: 2, height: level))
            }
            label(String(format: "%4.1f km", km), x: 460, y: y + 1,
                  font: .monospacedSystemFont(ofSize: 14, weight: .medium), color: ink)
            c.setFillColor(gray: 0.45, alpha: 0.22)
            c.fill(CGRect(x: 32, y: y - 20, width: 496, height: 0.5))
        }
        return c.makeImage()!
    }

    private static func paint(_ view: NSView, at origin: CGPoint, onto c: CGContext) {
        precondition(view.window == nil)
        c.saveGState()
        NSGraphicsContext.saveGraphicsState()
        c.translateBy(x: origin.x, y: origin.y)
        if view.isFlipped {
            c.translateBy(x: 0, y: view.bounds.height)
            c.scaleBy(x: 1, y: -1)
        }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: view.isFlipped)
        if let layer = view.layer, layer.backgroundColor != nil { layer.render(in: c) }
        view.draw(view.bounds)
        NSGraphicsContext.restoreGraphicsState()
        c.restoreGState()
        for child in view.subviews where !child.isHidden && !child.frame.isEmpty {
            let y = view.isFlipped ? view.bounds.height - child.frame.maxY : child.frame.minY
            paint(child, at: CGPoint(x: origin.x + child.frame.minX, y: origin.y + y), onto: c)
        }
    }

    static func renderAlbum(in directory: URL, scratch: URL) async throws {
        let background = LakeScene(night: true, scale: 1).draw()
        let document = journal()
        func frame(_ offset: Int) -> CGImage {
            document.cropping(to: CGRect(x: 0, y: offset * 2, width: 1_120, height: 784))!
        }
        func scene(_ offset: Int) -> CGContext {
            let c = bitmap(960, 600)
            c.draw(background, in: screen)
            c.draw(frame(offset), in: viewport)
            return c
        }
        let h = Harness(scratch, snapshot: scene(0).makeImage()!)
        h.select(viewport)
        func write(_ name: String, offset: Int) throws {
            h.layout()
            h.primary.layout()
            let overlay = bitmap(960, 600)
            paint(h.view, at: .zero, onto: overlay)
            let c = scene(offset)
            c.draw(overlay.makeImage()!, in: screen)
            guard let bytes = c.makeImage()?.screenshotPNG(), let png = ScreenshotFile.rasterOnlyPNG(bytes) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try png.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
        }
        try write("selection", offset: 0)
        h.entry!.performClick(nil)
        try await awaitCondition("album stream start") { h.starts == 1 }
        try write("preparing", offset: 0)
        for offset in stride(from: 0, through: 576, by: 96) {
            h.feed!.complete(frame(offset), at: h.mark)
            try await awaitCondition("album append \(offset)") { h.session?.state.pixelSize?.height == CGFloat(784 + offset * 2) }
        }
        h.view.keyDown(with: key(49))
        precondition(h.session?.state.mode == .automatic)
        try write("automatic", offset: 576)
        h.view.keyDown(with: key(49))
        h.feed!.complete(frame(0), at: h.mark)
        try await awaitCondition("album paused") { h.session?.state.needsRollback == true }
        try write("paused", offset: 0)
        h.run?.cancel()
        let samples = URL(fileURLWithPath: ".build/selection-outline", isDirectory: true)
        try FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true)
        let restore = Harness(scratch, snapshot: scene(0).makeImage()!)
        restore.select(viewport)
        func sample(_ name: String) throws {
            restore.layout()
            restore.primary.layout()
            let overlay = bitmap(960, 600)
            paint(restore.view, at: .zero, onto: overlay)
            let c = scene(0)
            c.draw(overlay.makeImage()!, in: screen)
            let clean = ScreenshotFile.rasterOnlyPNG(c.makeImage()!.screenshotPNG()!)!
            try clean.write(to: samples.appendingPathComponent(name + ".png"), options: .atomic)
        }
        let originalCrop = restore.view.selectedPixels!
        func checkCorners(frozen: Bool) {
            precondition(restore.view.isSelectionSizeDisabled == frozen)
            precondition(restore.size.state.handles.count == (frozen ? 0 : 8))
            precondition(restore.view.selectedPixels == originalCrop)
            for scale in [1, 2] {
                let picture = overlayImage(restore, scale: scale)
                let blue: [UInt8] = [0, 119, 246, 255]
                for a in [viewport.minX + 15, viewport.maxX - 15] {
                    for b in [viewport.minY + 1, viewport.maxY - 1.0 / CGFloat(scale) - 1] {
                        let arm = color(picture, at: CGPoint(x: a, y: b), scale: scale)
                        if frozen { precondition((1...4).contains(arm[3])) }
                        else { precondition(arm == blue) }
                    }
                }
                let line = color(picture, at: CGPoint(x: viewport.minX, y: viewport.midY), scale: scale)
                if scale == 2 { precondition(line == blue) }
                else if frozen { precondition((125...132).contains(line[3])) }
            }
        }
        checkCorners(frozen: false)
        restore.entry!.performClick(nil)
        try await awaitCondition("restore stream start") { restore.starts == 1 }
        checkCorners(frozen: true)
        restore.feed!.finish()
        try await awaitCondition("restore album") { restore.events.count == 1 }
        guard case .restore = restore.events[0] else { preconditionFailure() }
        checkCorners(frozen: false)
        try sample("restored")
        restore.view.showScrollMessage(nil)
        restore.select(CGRect(x: 410, y: 270, width: 34, height: 64))
        try sample("narrow")
        restore.select(CGRect(x: 310, y: 230, width: 300, height: 180))
        let tool = restore.primary.subviews.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "tool.rectangle" }!
        tool.performClick(nil)
        restore.layout()
        let canvas = restore.view.canvas!
        canvas.document!.append(CGRect(x: 30, y: 2, width: 540, height: 356))
        try sample("selected")
        canvas.document!.markup.selected = nil
        try sample("deselected")
        print("PASS real 1x/2x selection, freeze, failed startup, restore and four detached examples")
        print("PASS detached overlay album, 7 accepted frames, 1120 x 1936 pixels")
    }
}
