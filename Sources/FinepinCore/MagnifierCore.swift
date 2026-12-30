import AppKit

private extension CGRect {
    /// Match an unflipped AppKit canvas, including the left and top edges.
    func containsPointer(_ point: CGPoint) -> Bool {
        !isInfinite && size.width > 0 && size.height > 0
            && minX.isFinite && maxX.isFinite && minY.isFinite && maxY.isFinite
            && point.x >= minX && point.x < maxX && point.y > minY && point.y <= maxY
    }
}

struct MagnifierZoom: Equatable {
    let pixelsPerRow: Int

    init(pixelsPerRow: Int = 18) {
        self.pixelsPerRow = min(26, max(11, pixelsPerRow))
    }

    var radius: Int { (pixelsPerRow + 1) / 2 }
    var cellSize: CGFloat { (MagnifierPlacement.side - 4) / CGFloat(pixelsPerRow) }

    func zoomIn() -> Self { Self(pixelsPerRow: pixelsPerRow - 1) }
    func zoomOut() -> Self { Self(pixelsPerRow: pixelsPerRow + 1) }
}

/// Uses a single frozen image for both the visible grid and its center color.
final class MagnifierSampler {
    struct Sample {
        /// Fractional source coordinates, measured from the image's top left.
        let position: CGPoint
        let patch: CGImage
        /// Index of the sampled cell within the clipped patch.
        let centerCell: CGPoint
        let colorHex: String?

        // The bitmap starts at the top left, while the lens is unflipped.
        // A clipped neighborhood loses cells without stretching those left.
        func patchFrame(in lens: CGRect, zoom: MagnifierZoom) -> CGRect {
            let side = zoom.cellSize
            return CGRect(x: lens.midX - (centerCell.x + 0.5) * side,
                          y: lens.midY - (CGFloat(patch.height) - centerCell.y - 0.5) * side,
                          width: CGFloat(patch.width) * side, height: CGFloat(patch.height) * side)
        }
    }

    private let image: CGImage
    private let pixel: CGContext

    init?(image: CGImage) {
        let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let pixel = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                    bytesPerRow: 4, space: space, bitmapInfo: format) else { return nil }
        pixel.setBlendMode(.copy)
        self.pixel = pixel
        self.image = image
    }

    func sample(at point: CGPoint, in canvas: CGRect, zoom: MagnifierZoom = .init()) -> Sample? {
        guard canvas.containsPointer(point) else { return nil }
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        // Multiply first. Normalizing 13 / 1440 before scaling it back
        // puts the exact boundary just below 13 and samples the prior cell.
        let x = (point.x - canvas.minX) * width / canvas.width
        let y = (canvas.maxY - point.y) * height / canvas.height
        guard x.isFinite, y.isFinite else { return nil }
        let position = CGPoint(x: min(x, width.nextDown), y: min(y, height.nextDown))
        let cell = CGRect(x: floor(position.x), y: floor(position.y), width: 1, height: 1)
        let radius = CGFloat(zoom.radius)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let crop = cell.insetBy(dx: -radius, dy: -radius).intersection(bounds)
        guard let patch = image.cropping(to: crop) else { return nil }
        return Sample(position: position, patch: patch,
                      centerCell: CGPoint(x: cell.minX - crop.minX, y: cell.minY - crop.minY),
                      colorHex: color(in: cell))
    }

    private func color(in cell: CGRect) -> String? {
        guard let source = image.cropping(to: cell), let data = pixel.data else { return nil }
        pixel.draw(source, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let rgba = data.assumingMemoryBound(to: UInt8.self)
        let alpha = Double(rgba[3])
        guard alpha > 0 else { return nil }
        let rgb = (0..<3).map { UInt8(clamping: Int((Double(rgba[$0]) * 255 / alpha).rounded())) }
        return String(format: "#%02X%02X%02X", rgb[0], rgb[1], rgb[2])
    }

    @MainActor
    static func copyColor(_ value: String?, to pasteboard: NSPasteboard) -> Bool {
        guard let value, value.wholeMatch(of: /#[0-9A-F]{6}/) != nil else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(value, forType: .string)
    }
}

struct MagnifierPlacement {
    static let side: CGFloat = 128
    /// Clip to frame, then draw the full lens at drawingOrigin in frame-local coordinates.
    let frame: CGRect
    let drawingOrigin: CGPoint
    var lens: CGRect {
        CGRect(x: frame.minX + drawingOrigin.x, y: frame.minY + drawingOrigin.y,
               width: Self.side, height: Self.side)
    }

    init?(pointer: CGPoint, canvas: CGRect, selection: CGRect? = nil) {
        guard canvas.containsPointer(pointer) else { return nil }
        let side = Self.side
        let gap: CGFloat = 10
        let safe = canvas.insetBy(dx: 5, dy: 5)
        let left = pointer.x - gap - side
        let right = pointer.x + gap
        let top = pointer.y + gap
        let bottom = pointer.y - gap - side
        var best: (frame: CGRect, origin: CGPoint, rank: (Int, CGFloat, CGFloat))?
        for (x, y) in [(left, top), (right, top), (right, bottom), (left, bottom)] {
            let lens = CGRect(x: x, y: y, width: side, height: side)
            let visible = lens.intersection(canvas)
            guard !visible.isEmpty else { continue }
            let covered = visible.intersection(selection ?? .null)
            let overlap = covered.isEmpty ? 0 : covered.width * covered.height
            // Prefer a safe fit, then any clear patch, then the largest visible fallback.
            let priority = overlap > 0 ? 0 : (safe.contains(lens) ? 2 : 1)
            let rank = (priority, visible.width * visible.height, -overlap)
            if let best, best.rank >= rank { continue }
            best = (visible, CGPoint(x: x - visible.minX, y: y - visible.minY), rank)
        }
        guard let best else { return nil }
        frame = best.frame
        drawingOrigin = best.origin
    }
}
