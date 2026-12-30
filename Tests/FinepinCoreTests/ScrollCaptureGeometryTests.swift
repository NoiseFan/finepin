import CoreGraphics
import Testing
@testable import FinepinCore

struct ScrollCaptureGeometryTests {
    @Test(arguments: [CGFloat(1), CGFloat(2)])
    func backingPixelsAndRestoredCropsShareOneLogicalSource(scale: CGFloat) throws {
        let frame = CGRect(x: -960, y: 240, width: 960, height: 600)
        let backing = CGSize(width: 960 * scale, height: 600 * scale)
        let signature = PinDisplaySignature(id: 42, frame: frame, scale: scale,
                                            pixels: backing, rotation: 0, mode: 2)
        let extent = try #require(signature.captureDimensions(width: 960, height: 600))
        #expect(CGSize(width: extent.width, height: extent.height) == backing)
        #expect(signature.captureDimensions(width: 600, height: 960) == nil)
        let display = DisplaySnapshot(identifier: "display-42", pixelWidth: extent.width,
                                      pixelHeight: extent.height, scale: scale)
        let bounds = CGRect(origin: .zero, size: frame.size)
        let rect = CGRect(x: 20, y: 20, width: 120, height: 120)
        let pixels = try #require(SelectionSize.pixels(for: rect, in: bounds, image: backing))
        #expect(pixels == CGRect(x: 20 * scale, y: 460 * scale, width: 120 * scale, height: 120 * scale))
        #expect(pixels.width * pixels.height == 14_400 * scale * scale)

        var history = LastSelectionStore()
        let crop = SelectionRect(x: pixels.minX, y: pixels.minY, width: pixels.width, height: pixels.height)
        history.commitSuccessfulOutput(LastSelection(display: display, rect: crop))
        let candidate = try #require(history.restoreCandidate(for: display))
        let stored = CGRect(x: candidate.x, y: candidate.y, width: candidate.width, height: candidate.height)
        let restored = SelectionSize.points(for: stored, in: bounds, image: backing)
        #expect(restored == rect)
        #expect(SelectionSize.pixels(for: restored, in: bounds, image: backing) == pixels)
        #expect(history.restoreCandidate(for: DisplaySnapshot(identifier: "display-43", pixelWidth: extent.width,
                                                               pixelHeight: extent.height, scale: scale)) == nil)
        #expect(history.restoreCandidate(for: DisplaySnapshot(identifier: display.identifier, pixelWidth: extent.width,
                                                               pixelHeight: extent.height, scale: 3 - scale)) == nil)

        // Both the live pin and scroll adapters use this exact check before
        // assigning sourceRect in points and output width/height in pixels.
        let source = try #require(PinSource(displayID: 42, displaySize: frame.size, imageSize: backing,
                                            selection: pixels, signature: signature))
        #expect(source.matchesDisplay(width: 960, height: 600))
        #expect(!source.matchesDisplay(width: 1920, height: 1200))
        #expect(source.sourceRect == CGRect(x: 20, y: 460, width: 120, height: 120))
        #expect(source.selection.size == CGSize(width: 120 * scale, height: 120 * scale))
        #expect(PinSource(displayID: 43, displaySize: frame.size, imageSize: backing,
                          selection: pixels, signature: signature) == nil)
    }

    @Test func retinaKeepsHalfPointEdgesAndTestsAreaInPixels() throws {
        let bounds = CGRect(x: 0, y: 0, width: 960, height: 600)
        let backing = CGSize(width: 1920, height: 1200)
        let rect = CGRect(x: 11.5, y: 21, width: 16, height: 16)
        let pixels = try #require(SelectionSize.pixels(for: rect, in: bounds, image: backing))
        #expect(pixels == CGRect(x: 23, y: 1126, width: 32, height: 32))
        let source = try #require(PinSource(displayID: 42, displaySize: bounds.size,
                                            imageSize: backing, selection: pixels))
        #expect(source.sourceRect == CGRect(x: 11.5, y: 563, width: 16, height: 16))
        #expect(32 * 32 == Int(source.selection.width * source.selection.height))
    }

    @Test @MainActor func scaledModeAndDisconnection() async throws {
        let frame = CGRect(x: 960, y: -100, width: 1_440, height: 900)
        let signature = PinDisplaySignature(id: 7, frame: frame, scale: 2,
                                            pixels: CGSize(width: 2_560, height: 1_600), rotation: 0, mode: 5)
        let extent = try #require(signature.captureDimensions(width: 1_440, height: 900))
        #expect(extent.width == 2_880 && extent.height == 1_800)
        let pixels = CGRect(x: 2_560, y: 1_560, width: 320, height: 240)
        let source = try #require(PinSource(displayID: 7, displaySize: frame.size,
                                            imageSize: CGSize(width: extent.width, height: extent.height),
                                            selection: pixels, signature: signature))
        #expect(source.matchesDisplay(width: 1_440, height: 900))
        #expect(source.sourceRect == CGRect(x: 1_280, y: 780, width: 160, height: 120))
        let owner = PinStreamOwner(expected: signature)
        var stops = 0
        let ready = await owner.start({}, stop: { stops += 1 })
        #expect(ready && owner.accepts(signature))
        #expect(!owner.accepts(nil))
        await owner.waitForStop()
        #expect(!owner.accepts(signature) && stops == 1)
    }

    @Test func invalidDimensionsCannotReachAStream() {
        for scale in [CGFloat.nan, .infinity, 0, -1, 1.5] {
            let frame = CGRect(x: 0, y: 0, width: 101, height: 71)
            let signature = PinDisplaySignature(id: 1, frame: frame, scale: scale,
                                                pixels: frame.size, rotation: 0, mode: 0)
            #expect(signature.captureDimensions(width: 101, height: 71) == nil)
        }
    }
}
