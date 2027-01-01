import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
@MainActor
enum RegionEditorPNGSmoke {
    static func main() {
        do {
            for scale in [1, 2] { try check(scale) }
            print("RegionEditorPNG positive=2 negative=16 failures=0")
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }

    private static func check(_ scale: Int) throws {
        let palette: [RegionCopyFixture.RGB] = [
            .init(red: 220, green: 38, blue: 38), .init(red: 23, green: 182, blue: 77),
            .init(red: 23, green: 85, blue: 212), .init(red: 238, green: 191, blue: 27)
        ]
        let width = 224 * scale
        let height = 144 * scale
        func png(_ fault: String) throws -> Data {
            let w = fault == "size" ? width - 1 : width
            var bytes: [UInt8] = []
            for y in 0..<height {
                for x in 0..<w {
                    let row = fault == "flip" ? height - 1 - y : y
                    let left = 32 * scale + (fault == "shift" ? 1 : 0)
                    let marker = (left..<(left + 13 * scale)).contains(x) && (24 * scale..<33 * scale).contains(row)
                    let quadrant = (row < 53 * scale ? 0 : 2) + (x < 85 * scale ? 0 : 1)
                    let color = palette[marker && fault != "missing" ? 3 : quadrant]
                    let edge = (fault == "left" && x == 0) || (fault == "right" && x == w - 1)
                    bytes += [edge ? 255 : color.red, color.green, color.blue, fault == "alpha" && y == 0 ? 0 : 255]
                }
            }
            let output = NSMutableData()
            guard let provider = CGDataProvider(data: Data(bytes) as CFData),
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let image = CGImage(width: w, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                      bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                  let sink = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
                throw RunnerError.assertionFailed("PNG fixture unavailable")
            }
            CGImageDestinationAddImage(sink, image, nil)
            guard CGImageDestinationFinalize(sink) else { throw RunnerError.assertionFailed("PNG encoding failed") }
            return output as Data
        }

        let valid = try png("valid")
        try RegionSavePNGE2E.verify(valid, scale: CGFloat(scale), palette: palette)
        for fault in ["size", "shift", "flip", "missing", "left", "right", "alpha", "truncated"] {
            let data = try fault == "truncated" ? valid.dropLast() : png(fault)
            let reason = fault == "truncated" ? "save-decode" : (fault == "size" ? "save-size" : "save-pixel ")
            do {
                try RegionSavePNGE2E.verify(data, scale: CGFloat(scale), palette: palette)
            } catch RunnerError.assertionFailed(let detail) where detail.hasPrefix(reason) {
                print("REJECT scale=\(scale) fault=\(fault) \(detail)")
                continue
            }
            throw RunnerError.assertionFailed("accepted \(fault) at \(scale)x")
        }
    }
}
