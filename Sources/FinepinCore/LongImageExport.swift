import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// The editor always exports the entire document, including when only a
// slice is visible. Keep this shared PNG path independent of AppKit views.
extension EditorDocument {
    func outputPNG() -> Data? {
        guard let png = renderedImage()?.screenshotPNG() else { return nil }
        return markup.hasMosaic ? ScreenshotFile.rasterOnlyPNG(png) : png
    }
}

extension CGImage {
    func screenshotPNG() -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, self, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
