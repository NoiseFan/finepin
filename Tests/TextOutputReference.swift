import AppKit

/// Independent AppKit reference for the two test lines. No production text
/// layout, Core Text line objects, history, controls or export path are used.
@MainActor
enum TextOutputReference {
    private static let width = 256
    private static let height = 144

    private static func bitmap() -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    private static func reference(first: String = "AXB", caret: Bool = false) -> CGContext {
        let buffer = bitmap()
        for (index, color) in RegionToolbarSmoke.colors.enumerated() {
            buffer.setFillColor(color.cgColor)
            buffer.fill(CGRect(x: index % 2 * 128, y: index < 2 ? 72 : 0, width: 128, height: 72))
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        buffer.translateBy(x: 0, y: CGFloat(height))
        buffer.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: buffer, flipped: true)
        let font = NSFont.systemFont(ofSize: 26)
        let ink = NSColor(srgbRed: 0, green: 122 / 255, blue: 1, alpha: 1)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        let advance = NSLayoutManager().defaultLineHeight(for: font)
        (first as NSString).draw(at: NSPoint(x: 12, y: 10), withAttributes: attributes)
        ("Hello" as NSString).draw(at: NSPoint(x: 12, y: 10 + advance), withAttributes: attributes)
        if caret {
            buffer.setFillColor(ink.cgColor)
            buffer.fill(CGRect(x: 48, y: 13, width: 1, height: 26))
        }
        return buffer
    }

    private static func differences(_ lhs: CGContext, _ rhs: CGContext) -> Int {
        let a = lhs.data!.assumingMemoryBound(to: UInt8.self)
        let b = rhs.data!.assumingMemoryBound(to: UInt8.self)
        var count = 0
        for i in stride(from: 0, to: width * height * 4, by: 4) {
            if (0..<4).contains(where: { abs(Int(a[i + $0]) - Int(b[i + $0])) > 2 }) { count += 1 }
        }
        return count
    }

    static func verify(_ png: Data) throws {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == width && image.height == height else { throw RegionToolbarSmoke.Failure("invalid text PNG") }
        let actual = bitmap()
        actual.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let expected = reference()
        let wrong = differences(reference(first: "AZB"), expected)
        let leaked = differences(reference(caret: true), expected)
        let observed = differences(actual, expected)
        guard wrong > 0, leaked > 0, observed == 0 else {
            throw RegionToolbarSmoke.Failure("text mask differences=\(observed), wrong-letter=\(wrong), caret=\(leaked)")
        }
        print("PASS all 36864 text pixels, wrong-letter differences=\(wrong), caret differences=\(leaked)")
    }
}
