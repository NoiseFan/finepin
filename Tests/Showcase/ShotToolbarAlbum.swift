import AppKit

extension ShotToolbarLayoutSmoke {
    // Only the background is synthetic. Paint the production toolbar's own
    // layer, separators and NSButtons in their actual frames.
    static func render(_ toolbar: ShotToolbar, _ name: String) throws {
        precondition(toolbar.window == nil)
        let inset: CGFloat = 24
        let size = toolbar.bounds.insetBy(dx: -inset, dy: -inset).size
        let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(red: 0.82, green: 0.86, blue: 0.92, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.translateBy(x: inset, y: size.height - inset)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        toolbar.layer!.render(in: context)
        for view in toolbar.subviews where !view.isHidden {
            context.saveGState()
            context.translateBy(x: view.frame.minX, y: view.frame.minY)
            if let button = view as? NSButton {
                button.draw(button.bounds)
            } else {
                view.layer!.render(in: context)
            }
            context.restoreGState()
        }
        // Check actual opaque glyph pixels. AppKit can dim a disabled image
        // even when the button reports the intended contentTintColor.
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        for button in toolbar.subviews.compactMap({ $0 as? NSButton }) where !button.isHidden {
            let selected = button.accessibilityValue() as? String == String(localized: "toolbar.selected")
            let enabled = button.accessibilityIdentifier() == "cancel" ? 0xFF5C67 : (selected ? 0x007AFF : 0xE4E8EE)
            let expected = button.isEnabled ? enabled : 0x8B919A
            let left = Int((inset + button.frame.midX - 12) * scale)
            let top = Int((inset + button.frame.midY - 12) * scale)
            let side = Int(24 * scale)
            let found = (top..<(top + side)).contains { y in
                (left..<(left + side)).contains { x in
                    let i = y * context.bytesPerRow + x * 4
                    let color = Int(pixels[i]) << 16 | Int(pixels[i + 1]) << 8 | Int(pixels[i + 2])
                    return color == expected
                }
            }
            precondition(found, "\(name) \(button.identifier!.rawValue) tint")
        }
        let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
        guard let data = bitmap.representation(using: .png, properties: [:]),
              let png = ScreenshotFile.rasterOnlyPNG(data) else { throw CocoaError(.fileWriteUnknown) }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        try png.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
    }
}
