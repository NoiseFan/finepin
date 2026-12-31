import CoreGraphics
import Foundation

// 8-bit sRGB, premultiplied BGRA storage. A native word is AARRGGBB.
// Preserve the alpha of both inputs. Only the reference goes over white.
private struct ShadowRaster {
    let width: Int
    let height: Int
    let pixels: [UInt32]

    init(_ image: CGImage) throws {
        let w = image.width, h = image.height
        guard w > 0, h > 0, w <= 4096, h <= 4096, image.bitsPerComponent == 8,
              image.colorSpace?.name == CGColorSpace.sRGB,
              let srgb = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw RunnerError.assertionFailed("shadow-format expected=8-bit-sRGB actual=\(w)x\(h) bits=\(image.bitsPerComponent) sRGB=\(image.colorSpace?.name == CGColorSpace.sRGB)")
        }
        var words = [UInt32](repeating: 0, count: w * h)
        try words.withUnsafeMutableBytes { buffer in
            let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: srgb, bitmapInfo: format) else {
                throw RunnerError.assertionFailed("shadow-format missing-BGRA-context")
            }
            context.setBlendMode(.copy)
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        width = w
        height = h
        pixels = words
    }

    func extract(_ extent: CGRect) throws -> [UInt32] {
        guard extent == extent.integral, !extent.isEmpty,
              CGRect(x: 0, y: 0, width: width, height: height).contains(extent) else {
            throw RunnerError.desktopBlocked("shadow-reference invalid-footprint")
        }
        let xs = Int(extent.minX)..<Int(extent.maxX)
        let ys = Int(extent.minY)..<Int(extent.maxY)
        var raw = [UInt32]()
        raw.reserveCapacity(xs.count * ys.count)
        for y in 0..<height {
            for x in 0..<width {
                let p = pixels[y * width + x]
                if xs.contains(x), ys.contains(y) { raw.append(p) }
                else if p != 0 {
                    throw RunnerError.desktopBlocked("shadow-reference nonempty-padding x=\(x) y=\(y)")
                }
            }
        }
        return raw
    }
}

@MainActor
struct NativeShadowReference {
    private let extent: CGRect
    private let raw: [UInt32]
    private let frame: CGRect
    private let surface: CGSize

    init(image: CGImage, extent: CGRect, target: WindowCaptureTarget) throws {
        let source = try ShadowRaster(image)
        guard target.scale == 1, target.contentSize == CGSize(width: 480, height: 320),
              target.frame == target.frame.integral, target.frame.width == target.contentSize.width,
              target.frame.height > target.contentSize.height, target.markers.count == 4,
              source.width == 2 * Int(target.frame.width), source.height == 2 * Int(target.frame.height),
              extent.width > target.frame.width, extent.height > target.frame.height,
              extent.width < CGFloat(source.width), extent.height < CGFloat(source.height) else {
            throw RunnerError.desktopBlocked("shadow-reference expected=oversized-1x-window")
        }
        let raw = try source.extract(extent)
        let w = Int(extent.width), h = Int(extent.height)
        let frame = try Self.locate(raw, width: w, height: h, target: target)
        try Self.requireShadow(raw, width: w, height: h, frame: frame)
        self.raw = raw
        self.extent = extent
        self.frame = frame
        self.surface = CGSize(width: source.width, height: source.height)
    }

    func requireStable(_ image: CGImage) throws {
        let other = try ShadowRaster(image)
        guard surface == CGSize(width: other.width, height: other.height) else {
            throw RunnerError.desktopBlocked("shadow-reference second-surface-changed")
        }
        let second = try other.extract(extent)
        if let i = raw.indices.first(where: { second[$0] != raw[$0] }) {
            let width = Int(extent.width)
            throw RunnerError.desktopBlocked("shadow-reference unstable x=\(i % width) y=\(i / width) first=\(String(raw[i], radix: 16)) second=\(String(second[i], radix: 16))")
        }
        print("STEP_PASS name=stable-native-shadow samples=2 pixels=\(raw.count) extent=\(extent) frame=\(frame)")
    }

    private static func locate(_ raw: [UInt32], width: Int, height: Int, target: WindowCaptureTarget) throws -> CGRect {
        // Determine the window from its native opaque bounds, independently of
        // the saved PNG. Cross-check against every unscaled marker and the stamp.
        var x0 = width, y0 = height, x1 = 0, y1 = 0
        for (i, p) in raw.enumerated() where p >> 24 == 255 {
            let x = i % width, y = i / width
            x0 = min(x0, x); y0 = min(y0, y)
            x1 = max(x1, x + 1); y1 = max(y1, y + 1)
        }
        let frame = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        print("REFERENCE_ANCHOR opaque=\(frame) target=\(target.frame.size) margins=\(x0),\(width-x1),\(y0),\(height-y1)")
        guard x0 > 0, y0 > 0, x1 < width, y1 < height, x1 > x0, y1 > y0, frame.size == target.frame.size else {
            throw RunnerError.desktopBlocked("shadow-reference expected=original-frame-with-four-margins")
        }
        func color(_ rgb: RegionCopyFixture.RGB) -> UInt32 {
            0xff000000 | UInt32(rgb.red) << 16 | UInt32(rgb.green) << 8 | UInt32(rgb.blue)
        }
        let title = target.frame.height - target.contentSize.height
        for (i, marker) in target.markers.enumerated() {
            let rect = marker.rect.offsetBy(dx: frame.minX, dy: frame.minY + title)
            let value = color(marker.color)
            let count = raw.reduce(0) { $0 + ($1 == value ? 1 : 0) }
            guard frame.contains(rect), rect == rect.integral, count == Int(rect.width * rect.height) else {
                throw RunnerError.desktopBlocked("shadow-reference marker=\(i) expected=\(rect) exact=\(count)")
            }
            for y in Int(rect.minY)..<Int(rect.maxY) {
                for x in Int(rect.minX)..<Int(rect.maxX) where raw[y * width + x] != value {
                    throw RunnerError.desktopBlocked("shadow-reference misplaced-marker=\(i) x=\(x) y=\(y)")
                }
            }
            print("REFERENCE_MARKER index=\(i) rect=\(rect) exact=\(count) covered=\(i == 3)")
        }
        let stamp = target.titleStamp.offsetBy(dx: frame.minX, dy: frame.minY)
        guard stamp.size == CGSize(width: 16, height: 8), frame.contains(stamp),
              stamp.maxY <= frame.minY + title,
              raw[Int(stamp.midY) * width + Int(stamp.midX)] == color(WindowCaptureTarget.stampColor) else {
            throw RunnerError.desktopBlocked("shadow-reference missing-title-stamp")
        }
        return frame
    }

    private static func requireShadow(_ raw: [UInt32], width: Int, height: Int, frame: CGRect) throws {
        let left = Int(frame.minX), right = Int(frame.maxX), top = Int(frame.minY), bottom = Int(frame.maxY)
        let mx = Int(frame.midX), my = Int(frame.midY)
        func ray(_ side: String, _ depth: Int, _ index: (Int) -> Int) throws {
            var levels = Set<UInt32>()
            var reach = 0
            var hasClear = false
            for d in 0..<depth {
                let p = raw[index(d)], a = p >> 24
                if a == 0 { hasClear = true; continue }
                guard a < 255 else { throw RunnerError.desktopBlocked("shadow-reference opaque-outside-frame") }
                if p & 0x00ffffff != a * 0x010101 { levels.insert(a) }
                reach = d + 1
            }
            print("REFERENCE_ALPHA side=\(side) depth=\(depth) reach=\(reach) levels=\(levels.count) clear=\(hasClear)")
            // No required thickness, symmetry or monotonicity. Even alpha 1
            // participates in the exact comparison, including after a zero.
            guard levels.count > 1, hasClear else {
                throw RunnerError.desktopBlocked("shadow-reference missing-native-fade side=\(side)")
            }
        }
        try ray("left", left) { my * width + left - 1 - $0 }
        try ray("right", width - right) { my * width + right + $0 }
        try ray("top", top) { (top - 1 - $0) * width + mx }
        try ray("bottom", height - bottom) { (bottom + $0) * width + mx }
        for i in [0, width - 1, (height - 1) * width, raw.count - 1] where raw[i] != 0 {
            throw RunnerError.desktopBlocked("shadow-reference expected=clear-native-corners")
        }
    }

    func verify(_ png: Data) throws {
        let output = try ShadowRaster(RegionSavePNGE2E.decodePNG(png))
        guard output.width == Int(extent.width), output.height == Int(extent.height) else {
            throw RunnerError.assertionFailed("shadow-extent expected=\(extent.size) actual=\(output.width)x\(output.height) frame=\(frame)")
        }
        var clear = 0, partial = 0, solid = 0, mismatches = 0
        var first: String?
        for i in raw.indices {
            let p = raw[i], a = p >> 24
            let r = p >> 16 & 255, g = p >> 8 & 255, b = p & 255
            guard max(r, g, b) <= a else {
                throw RunnerError.desktopBlocked("shadow-reference non-premultiplied-channel index=\(i)")
            }
            // Each sRGB premultiplied channel over white is C + (255 - A).
            // Do not draw the output on white: transparent output must fail.
            let white = 255 - a
            let expected: UInt32 = 0xff000000 | ((r + white) << 16) | ((g + white) << 8) | (b + white)
            let actual = output.pixels[i]
            if a == 0 { clear += 1 } else if a == 255 { solid += 1 } else { partial += 1 }
            if actual != expected {
                mismatches += 1
                if first == nil {
                    let x = i % output.width, y = i / output.width
                    first = "x=\(x) y=\(y) inFrame=\(frame.contains(CGPoint(x: x, y: y))) alpha=\(a) raw=\(String(p, radix: 16)) expected=\(String(expected, radix: 16)) actual=\(String(actual, radix: 16))"
                }
            }
        }
        let summary = "dimensions=\(output.width)x\(output.height) clear=\(clear) partial=\(partial) opaque=\(solid) checked=\(raw.count) mismatches=\(mismatches)"
        if let first { throw RunnerError.assertionFailed("shadow-white-background \(summary) \(first)") }
        print("STEP_PASS name=shadow-white-background \(summary)")
    }
}
