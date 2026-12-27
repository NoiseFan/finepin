import AppKit
import CoreGraphics

@main
struct FinepinMagnifierTests {
    static func main() {
        testZoomBounds()
        testPixelSampling()
        testFractionalPosition()
        testPlacementAtEdge()
        testColorCopyValidation()
        print("FINEPIN_MAGNIFIER_TESTS_PASS cases=5")
    }

    private static func testZoomBounds() {
        let standard = FinepinMagnifierZoom.standard
        precondition(standard.pixelsPerRow == 18)
        precondition(standard.cells == 19)
        precondition(FinepinMagnifierZoom(pixelsPerRow: 11).stepped(increasing: true).pixelsPerRow == 11)
        precondition(FinepinMagnifierZoom(pixelsPerRow: 26).stepped(increasing: false).pixelsPerRow == 26)
        precondition(standard.stepped(increasing: true).pixelsPerRow == 17)
        precondition(standard.stepped(increasing: false).pixelsPerRow == 19)
    }

    private static func testPixelSampling() {
        let context = makeContext(width: 2, height: 2)
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        bytes[0] = 0x21
        bytes[1] = 0x28
        bytes[2] = 0x30
        bytes[3] = 0xFF
        let image = context.makeImage()!
        let sampler = FinepinPixelSampler(image: image)
        precondition(sampler.hex(at: CGPoint(x: 0, y: 0)) == "#212830")
        precondition(sampler.hex(at: CGPoint(x: 9, y: 9)) == nil)
        precondition(sampler.neighborhood(around: CGPoint(x: 0, y: 0), side: 19) != nil)
    }

    private static func testFractionalPosition() {
        let context = makeContext(width: 100, height: 50)
        let sampler = FinepinPixelSampler(image: context.makeImage()!)
        let point = sampler.position(at: CGPoint(x: 25, y: 10), in: CGRect(x: 0, y: 0, width: 50, height: 20))!
        precondition(point == CGPoint(x: 50, y: 25))
        precondition(sampler.position(at: CGPoint(x: 50, y: 20), in: CGRect(x: 0, y: 0, width: 50, height: 20)) == nil)
    }

    private static func testPlacementAtEdge() {
        let placement = FinepinMagnifierLayout.placement(
            size: CGSize(width: 124, height: 124),
            details: CGRect(x: 60, y: 60, width: 4, height: 4),
            near: CGPoint(x: 2, y: 2),
            area: CGRect(x: 0, y: 0, width: 400, height: 300),
            avoiding: nil
        )!
        precondition(placement.frame.minX >= 0)
        precondition(placement.frame.minY >= 0)
        precondition(placement.frame.maxX <= 400)
        precondition(placement.frame.maxY <= 300)
    }

    private static func testColorCopyValidation() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("FinepinMagnifierTests"))
        precondition(FinepinColorCopy.copy("#212830", to: pasteboard))
        precondition(pasteboard.string(forType: NSPasteboard.PasteboardType.string) == "#212830")
        precondition(!FinepinColorCopy.copy("#21283", to: pasteboard))
        precondition(pasteboard.string(forType: NSPasteboard.PasteboardType.string) == "#212830")
    }

    private static func makeContext(width: Int, height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)!
    }
}
