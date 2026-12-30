import CoreImage
import Foundation

/// Independent oracle. Run a full-size filter, then select pixels in CPU
/// memory. Never invoke production sampling, clipping, history or composition.
enum MosaicReference {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    static let context = CIContext()

    static func bitmap(_ w: Int, _ h: Int) -> CGContext {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    static func pattern(_ w: Int = 137, _ h: Int = 103, transparent: Bool = false) -> CGImage {
        let source = bitmap(w, h)
        let bytes = source.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<h {
            for x in 0..<w {
                let i = 4 * (y * w + x)
                if transparent && (7...8).contains(x) && (7...8).contains(y) { continue }
                let alpha = transparent && y > h / 2 ? 127 : 255
                bytes[i] = UInt8((13 * x + 7 * y) % alpha)
                bytes[i + 1] = UInt8((3 * x + 19 * y) % alpha)
                bytes[i + 2] = UInt8((23 * x + 5 * y) % alpha)
                bytes[i + 3] = UInt8(alpha)
            }
        }
        return source.makeImage()!
    }

    static func pixels(_ image: CGImage) -> [UInt32] {
        let target = bitmap(image.width, image.height)
        target.setBlendMode(.copy)
        target.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Array(UnsafeBufferPointer(start: target.data!.assumingMemoryBound(to: UInt32.self),
                                         count: image.width * image.height))
    }

    static func expected(_ image: CGImage, crop: CGRect, layers: [(CGRect, Int)]) -> [UInt32] {
        let base = CIImage(cgImage: image)
        let original = pixels(image)
        let planes = layers.map { rect, size in
            let output = base.clampedToExtent().applyingFilter(
                "CIPixellate", parameters: [kCIInputScaleKey: size, kCIInputCenterKey: CIVector(x: 0, y: base.extent.maxY)]
            )
            return (rect, pixels(context.createCGImage(output, from: base.extent, format: .RGBA8, colorSpace: space)!))
        }
        var result: [UInt32] = []
        for y in Int(crop.minY)..<Int(crop.maxY) {
            for x in Int(crop.minX)..<Int(crop.maxX) {
                let i = y * image.width + x
                let sample = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
                result.append(planes.last { $0.0.contains(sample) }?.1[i] ?? original[i])
            }
        }
        return result
    }

    static func differences(_ actual: [UInt32], _ expected: [UInt32]) -> Int {
        zip(actual, expected).filter { $0 != $1 }.count + abs(actual.count - expected.count)
    }
}
