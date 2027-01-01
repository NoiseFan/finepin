import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
@MainActor
enum WindowEditorEdgesSmoke {
    private enum Fault: CaseIterable { case none, left, right, both, top, bottom }
    private static let canvas = CGSize(width: 512, height: 384)
    private static let target = WindowCaptureTarget(
        frame: CGRect(x: 0, y: 0, width: 480, height: 348),
        contentSize: CGSize(width: 480, height: 320), scale: 1,
        titleStamp: CGRect(x: 440, y: 10, width: 16, height: 8)
    )

    static func main() {
        do {
            for fault in Fault.allCases {
                let data = try png(fault)
                // The original interior check deliberately cannot see this damage.
                try WindowPNG.verify(data, canvasSize: canvas, target: target)
                do {
                    try WindowPNG.verify(data, canvasSize: canvas, target: target, requireContentEdges: true)
                } catch RunnerError.assertionFailed(let reason)
                    where fault != .none && reason.hasPrefix("window-png content ") {
                    print("REJECT fault=\(fault) \(reason)")
                    continue
                }
                guard fault == .none else { throw RunnerError.assertionFailed("accepted fault=\(fault)") }
            }
            print("WindowEditorEdges originalAccepted=6 valid=1 rejected=5 failures=0")
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }

    private static func png(_ fault: Fault) throws -> Data {
        let width = Int(canvas.width), height = Int(canvas.height)
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        typealias RGB = RegionCopyFixture.RGB
        func fill(_ rect: CGRect, _ color: RGB) {
            for y in Int(rect.minY)..<Int(rect.maxY) {
                for x in Int(rect.minX)..<Int(rect.maxX) {
                    let i = (width * y + x) * 4
                    bytes[i] = color.red
                    bytes[i + 1] = color.green
                    bytes[i + 2] = color.blue
                }
            }
        }
        // Asymmetric shadow, title detail and stamp. Leave a native border
        // and clipped bottom corners even on the undamaged control image.
        let gray = RGB(red: 187, green: 187, blue: 187)
        let white = RGB(red: 255, green: 255, blue: 255)
        fill(CGRect(x: 7, y: 6, width: 496, height: 368), gray)
        for x in stride(from: 200, to: 300, by: 10) {
            fill(CGRect(x: x, y: 18, width: 3, height: 10), white)
        }
        fill(target.titleStamp.offsetBy(dx: 12, dy: 10), WindowCaptureTarget.stampColor)
        let content = CGRect(x: 12, y: 38, width: 480, height: 320)
        fill(content.insetBy(dx: 1, dy: 1), target.background)
        for marker in target.markers {
            fill(marker.rect.offsetBy(dx: 12, dy: 38), marker.color)
        }
        for x in [12, 480] { fill(CGRect(x: x, y: 346, width: 12, height: 12), white) }
        if fault == .left || fault == .both { fill(CGRect(x: 12, y: 38, width: 8, height: 320), white) }
        if fault == .right || fault == .both { fill(CGRect(x: 484, y: 38, width: 8, height: 320), white) }
        if fault == .top { fill(CGRect(x: 12, y: 38, width: 480, height: 8), white) }
        if fault == .bottom { fill(CGRect(x: 12, y: 350, width: 480, height: 8), white) }

        let data = NSMutableData()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let sink = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw RunnerError.assertionFailed("window-edge fixture unavailable")
        }
        CGImageDestinationAddImage(sink, image, nil)
        guard CGImageDestinationFinalize(sink) else { throw RunnerError.assertionFailed("window-edge encode failed") }
        return data as Data
    }
}
