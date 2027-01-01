import CoreGraphics
import Foundation
import zlib

struct WindowCaptureTarget {
    struct Marker {
        let rect: CGRect
        let color: RegionCopyFixture.RGB
        // In points from the top left of the content view, excluding the title bar.
        var point: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
    }

    let frame: CGRect // AppKit screen coordinates, including title bar, excluding shadow.
    let contentSize: CGSize
    let scale: CGFloat
    let titleStamp: CGRect // Top-left origin in the outer frame, in points.
    var markers: [Marker] { Self.markers }
    var background: RegionCopyFixture.RGB { Self.background }

    static let background = RegionCopyFixture.RGB(red: 46, green: 56, blue: 71)
    static let stampColor = RegionCopyFixture.RGB(red: 20, green: 179, blue: 233)
    static let markers: [Marker] = [
        .init(rect: CGRect(x: 64, y: 48, width: 104, height: 88), color: .init(red: 220, green: 38, blue: 38)),
        .init(rect: CGRect(x: 292, y: 68, width: 100, height: 78), color: .init(red: 23, green: 182, blue: 77)),
        .init(rect: CGRect(x: 96, y: 192, width: 128, height: 80), color: .init(red: 23, green: 85, blue: 212)),
        .init(rect: CGRect(x: 320, y: 180, width: 90, height: 88), color: .init(red: 238, green: 191, blue: 27))
    ]
}

@MainActor
enum WindowPNG {
    // A decoder can recover partial pixels. Check chunk lengths and checksums
    // as well as the existing single-image, IEND and ImageIO checks.
    private static func checkChunks(_ png: Data) throws {
        let invalid = RunnerError.assertionFailed("window-png expected=intact-single-PNG actual=broken-chunks")
        try png.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                  bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { throw invalid }
            func read(_ index: Int) -> UInt32 {
                UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: index, as: UInt32.self))
            }
            var offset = 8
            var hasData = false
            while bytes.count - offset >= 12 {
                let length = Int(read(offset))
                guard length <= 0x7fffffff, length <= bytes.count - offset - 12,
                      crc32(0, base + offset + 4, UInt32(length + 4)) == read(offset + 8 + length) else { throw invalid }
                let tag = String(decoding: bytes[(offset + 4)..<(offset + 8)], as: UTF8.self)
                guard (offset == 8) == (tag == "IHDR"), !["acTL", "fcTL", "fdAT"].contains(tag) else { throw invalid }
                if tag == "IDAT" { hasData = true }
                offset += length + 12
                if tag == "IEND" {
                    guard hasData, length == 0, offset == bytes.count else { throw invalid }
                    return
                }
            }
            throw invalid
        }
    }

    private struct Area {
        var bounds = CGRect.null
        var count = 0
        mutating func include(_ x: Int, _ y: Int) {
            bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
            count += 1
        }
    }

    static func verify(_ png: Data, canvasSize: CGSize, target: WindowCaptureTarget,
                       requireContentEdges: Bool = false) throws {
        let titleStamp = target.titleStamp
        let stampColor = WindowCaptureTarget.stampColor
        let background = target.background
        try checkChunks(png)
        let image = try RegionSavePNGE2E.decodePNG(png)
        let scale = target.scale
        let size = CGSize(width: image.width, height: image.height)
        let canvas = CGRect(origin: .zero, size: size)
        let titleHeight = target.frame.height - target.contentSize.height
        let transform = CGAffineTransform(scaleX: scale, y: scale)
        let frame = CGRect(origin: .zero, size: target.frame.size).applying(transform)
        let title = CGRect(x: 0, y: 0, width: target.frame.width, height: titleHeight)
        print("WINDOW_PNG pixels=\(size) preview=\(canvasSize) frame=\(target.frame.size) content=\(target.contentSize) scale=\(scale)")
        guard target.markers.count == 4, target.contentSize == CGSize(width: 480, height: 320),
              target.frame.width == target.contentSize.width, scale == 1 || scale == 2,
              titleHeight >= 8, title.contains(titleStamp), titleStamp.size == CGSize(width: 16, height: 8),
              image.width <= 4096, image.height <= 4096 else {
            throw RunnerError.assertionFailed("window-png expected=bounded-fixture-and-native-title actual=\(titleStamp)")
        }

        let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: space, bitmapInfo: format),
              let data = context.data else { throw RunnerError.assertionFailed("window-png missing-sRGB-buffer") }
        context.setBlendMode(.copy)
        context.draw(image, in: canvas)
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        defer { withExtendedLifetime(context) {} }
        let colors = target.markers.map(\.color) + [stampColor]
        let expected = target.markers.map { $0.rect.offsetBy(dx: 0, dy: titleHeight).applying(transform) }
            + [titleStamp.applying(transform)]
        var areas = Array(repeating: Area(), count: colors.count)
        var near = areas
        var translucent = 0
        for y in 0..<image.height {
            for x in 0..<image.width {
                let pixel = pixels + 4 * (y * image.width + x)
                guard pixel[3] == 255 else { translucent += 1; continue }
                for i in colors.indices {
                    let color = colors[i]
                    if pixel[0] == color.red, pixel[1] == color.green, pixel[2] == color.blue {
                        areas[i].include(x, y)
                    }
                    // Diagnostic only. A near-color pixel never satisfies an assertion.
                    if abs(Int(pixel[0]) - Int(color.red)) <= 6, abs(Int(pixel[1]) - Int(color.green)) <= 6,
                       abs(Int(pixel[2]) - Int(color.blue)) <= 6 { near[i].include(x, y) }
                }
            }
        }
        // Report every extent before failing, including when capture shrank the
        // content to fit a shadow inside an unchanged output pixel rectangle.
        for i in colors.indices {
            print("WINDOW_MARKER index=\(i) expectedInFrame=\(expected[i]) actual=\(areas[i].bounds) exactPixels=\(areas[i].count) nearby=\(near[i].bounds)")
        }
        guard canvas.size == CGRect(origin: .zero, size: canvasSize).applying(transform).size,
              canvas.contains(frame), translucent == 0 else {
            throw RunnerError.assertionFailed("window-png expected=opaque-native-size actual=\(size) translucent=\(translucent)")
        }
        guard areas[0].count > 0 else { throw RunnerError.assertionFailed("window-png missing-anchor") }
        // Native shadow padding can be asymmetric. Permit one translation only,
        // with no scaling, trimming, or independently realigning the other marks.
        let dx = areas[0].bounds.minX - expected[0].minX, dy = areas[0].bounds.minY - expected[0].minY
        let outer = frame.offsetBy(dx: dx, dy: dy)
        guard canvas.contains(outer) else {
            throw RunnerError.assertionFailed("window-png expected=complete-frame actual=\(outer) canvas=\(canvas)")
        }
        for i in target.markers.indices {
            let required = expected[i].offsetBy(dx: dx, dy: dy)
            guard areas[i].bounds == required, areas[i].count == Int(required.width * required.height) else {
                throw RunnerError.assertionFailed("window-png marker=\(i) expected=\(required) actual=\(areas[i].bounds) count=\(areas[i].count)")
            }
        }

        // Use pixel distances from the fixture specification, independent of
        // both the preview and any padding inferred from the saved image.
        let centers = areas.prefix(4).map { CGPoint(x: $0.bounds.midX, y: $0.bounds.midY) }
        let spacing = centers.map { CGPoint(x: $0.x - centers[0].x, y: $0.y - centers[0].y) }
        let offsets = [CGPoint.zero, CGPoint(x: 226, y: 15), CGPoint(x: 44, y: 140), CGPoint(x: 249, y: 132)]
        guard spacing == offsets.map({ $0.applying(transform) }) else {
            throw RunnerError.assertionFailed("window-spacing expected=\(offsets) scale=\(scale) actual=\(spacing)")
        }
        print("WINDOW_SPACING centers=\(centers) offsets=\(spacing)")

        // The editor can keep the original dimensions and markers while
        // cropping and padding the edges. Check the straight sides too, leaving
        // the outer 2 pt for native borders and 16 pt at each rounded corner.
        let content = CGRect(x: dx, y: dy + titleHeight * scale, width: frame.width,
                             height: target.contentSize.height * scale)
        let interior = content.insetBy(dx: 16 * scale, dy: 16 * scale)
        let checked = requireContentEdges ? content.insetBy(dx: 2 * scale, dy: 2 * scale) : interior
        let marks = areas.prefix(4).map(\.bounds)
        for y in Int(checked.minY)..<Int(checked.maxY) {
            let middle = y >= Int(interior.minY) && y < Int(interior.maxY)
            let row = middle ? checked : interior
            for x in Int(row.minX)..<Int(row.maxX) {
                let p = pixels + 4 * (y * image.width + x)
                if p[0] == background.red, p[1] == background.green, p[2] == background.blue { continue }
                guard marks.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) else {
                    throw RunnerError.assertionFailed("window-png content x=\(x) y=\(y) actual=\(p[0]),\(p[1]),\(p[2])")
                }
            }
        }
        if requireContentEdges {
            print("STEP_PASS name=window-editor-edges content=\(content) straightSides=\(checked)")
        }
        let stampBounds = titleStamp.applying(transform).offsetBy(dx: dx, dy: dy)
        // AppKit may position an accessory between device pixels. Allow
        // antialiasing on the boundary, never a shifted or detached stamp.
        guard stampBounds.integral.contains(areas[4].bounds) else {
            throw RunnerError.assertionFailed("window-title expected=\(stampBounds) actual=\(areas[4].bounds)")
        }
        let stamp = stampBounds.insetBy(dx: 2, dy: 2)
        for y in Int(ceil(stamp.minY))..<Int(floor(stamp.maxY)) {
            for x in Int(ceil(stamp.minX))..<Int(floor(stamp.maxX)) {
                let p = pixels + 4 * (y * image.width + x)
                guard p[0] == stampColor.red, p[1] == stampColor.green, p[2] == stampColor.blue else {
                    throw RunnerError.assertionFailed("window-png missing-native-title-stamp x=\(x) y=\(y)")
                }
            }
        }
        // A detached stamp on an otherwise blank title strip is insufficient.
        // Look for repeated glyph edges away from the stamp and traffic lights.
        let text = title.applying(transform).offsetBy(dx: dx, dy: dy).insetBy(dx: frame.width / 4, dy: 2)
        var rows = 0
        for y in Int(ceil(text.minY))..<Int(floor(text.maxY)) {
            var edges = 0
            for x in Int(ceil(text.minX))..<Int(floor(text.maxX)) {
                let pixel = pixels + 4 * (y * image.width + x)
                if abs(Int(pixel[1]) - Int(pixel[-3])) >= 24 { edges += 1 }
            }
            if edges >= 6 { rows += 1 }
        }
        guard rows >= 3 else {
            throw RunnerError.assertionFailed("window-png expected=title-detail actual=contrast-rows:\(rows)")
        }
        print("STEP_PASS name=window-original-png outer=\(outer) titleStamp=\(stamp) contrastRows=\(rows) unscaled-markers=4 covered=3")
    }
}
