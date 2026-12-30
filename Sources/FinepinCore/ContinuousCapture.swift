import CoreImage
import ScreenCaptureKit

enum ContinuousCapture {
    case livePin, scroll

    func configuration(for source: PinSource) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = source.sourceRect
        configuration.width = Int(source.selection.width)
        configuration.height = Int(source.selection.height)
        configuration.queueDepth = 3
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = false
        if self == .livePin {
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 12)
        }
        return configuration
    }
}

struct StreamFrameRenderer: Sendable {
    private let context = CIContext(options: [.cacheIntermediates: false])

    func image(from pixels: CVPixelBuffer) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let source = CIImage(cvPixelBuffer: pixels)
        return context.createCGImage(source, from: source.extent, format: .RGBA8, colorSpace: space)
    }
}
