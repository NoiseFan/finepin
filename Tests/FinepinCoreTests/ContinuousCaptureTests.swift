import ScreenCaptureKit
import Testing
@testable import FinepinCore

struct ContinuousCaptureTests {
    @Test func livePinAndScrollShareTheCropButNotTheFrameRate() throws {
        let source = try #require(PinSource(displayID: 42, displaySize: CGSize(width: 800, height: 600),
                                            imageSize: CGSize(width: 1600, height: 1200),
                                            selection: CGRect(x: 35, y: 13, width: 241, height: 120)))
        let pin = ContinuousCapture.livePin.configuration(for: source)
        let scroll = ContinuousCapture.scroll.configuration(for: source)
        for configuration in [pin, scroll] {
            #expect(configuration.sourceRect == CGRect(x: 17.5, y: 6.5, width: 120.5, height: 60))
            #expect(configuration.width == 241 && configuration.height == 120)
            #expect(configuration.queueDepth == 3)
            #expect(configuration.pixelFormat == kCVPixelFormatType_32BGRA)
            #expect(!configuration.showsCursor)
        }
        #expect(pin.minimumFrameInterval == CMTime(value: 1, timescale: 12))
        #expect(scroll.minimumFrameInterval == SCStreamConfiguration().minimumFrameInterval)
    }

    @Test func bgraFramesKeepTheirColorsAndOrientationInSRGB() throws {
        var storage: CVPixelBuffer?
        let result = CVPixelBufferCreate(nil, 2, 2, kCVPixelFormatType_32BGRA, nil, &storage)
        try #require(result == kCVReturnSuccess)
        let pixels = try #require(storage)
        do {
            try #require(CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
            let base = try #require(CVPixelBufferGetBaseAddress(pixels))
            let top = base.assumingMemoryBound(to: UInt32.self)
            let bottom = base.advanced(by: CVPixelBufferGetBytesPerRow(pixels)).assumingMemoryBound(to: UInt32.self)
            top[0] = 0xffff0000
            top[1] = 0xff00ff00
            bottom[0] = 0xff0000ff
            bottom[1] = 0xffffffff
        }
        let image = try #require(StreamFrameRenderer().image(from: pixels))
        #expect(image.width == 2 && image.height == 2)
        #expect(image.bitsPerComponent == 8 && image.bitsPerPixel == 32)
        #expect(image.colorSpace?.name == CGColorSpace.sRGB)
        #expect(MosaicReference.pixels(image) == [0xff0000ff, 0xff00ff00, 0xffff0000, 0xffffffff])
    }
}
