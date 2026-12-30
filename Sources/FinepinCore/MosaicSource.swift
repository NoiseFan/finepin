import CoreGraphics
import CoreImage

/// A session shares a bounded set of full-resolution pixelated planes. Stroke
/// rectangles just clip a plane, so neither movement nor repeated strokes of
/// the same size require filtering. Undo/redo never own bitmap references.
final class MosaicSource {
    static let sizes = 4...64
    static let initialSize = 16

    let image: CGImage
    private let makeGrid: (CGImage, Int) -> CGImage?
    private let capacity: Int
    private var grids: [Int: CGImage] = [:]
    private var order: [Int] = []
    private(set) var byteCount = 0

    // Keep just one 4K-or-smaller flattened frame during creation drags.
    // An edit, a different crop, or any change of stack must miss this key.
    private var preview: (crop: CGImage, offset: CGPoint, marks: [ShapeMark], image: CGImage)?
    var previewBytes: Int { preview.map { $0.image.bytesPerRow * $0.image.height } ?? 0 }

    func committedPreview(for document: EditorDocument) -> CGImage? {
        if let preview, preview.crop === document.image, preview.offset == document.offset,
           preview.marks == document.markup.marks { return preview.image }
        preview = nil
        let limit = 32 * 1024 * 1024
        guard document.image.width * document.image.height * 4 <= limit,
              let image = document.renderedImage(), image.bytesPerRow * image.height <= limit else { return nil }
        preview = (document.image, document.offset, document.markup.marks, image)
        return image
    }

    init(image: CGImage, capacity: Int = 192 * 1024 * 1024,
         origin: CGPoint = .zero, makeGrid: ((CGImage, Int) -> CGImage?)? = nil) {
        self.image = image
        self.capacity = capacity
        self.makeGrid = makeGrid ?? { Self.sample($0, block: $1, origin: origin) }
    }

    func grid(for block: Int) -> CGImage? {
        guard Self.sizes.contains(block) else { return nil }
        if let grid = grids[block] { return grid }
        guard let grid = makeGrid(image, block), grid.width == image.width, grid.height == image.height else {
            return nil
        }
        let cost = grid.bytesPerRow * grid.height
        guard cost <= capacity else { return grid }
        while byteCount + cost > capacity, let oldest = order.first {
            order.removeFirst()
            if let evicted = grids.removeValue(forKey: oldest) {
                byteCount -= evicted.bytesPerRow * evicted.height
            }
        }
        byteCount += cost
        order.append(block)
        grids[block] = grid
        return grid
    }

    // Keep the native resolution. Even samplingNearest() on a
    // downscaled CI graph can average adjacent cells, including their alpha.
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func sample(_ image: CGImage, block: Int, origin: CGPoint = .zero) -> CGImage? {
        guard sizes.contains(block), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let filter = CIFilter(name: "CIPixellate") else { return nil }
        let base = CIImage(cgImage: image)
        filter.setValue(base.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(CIVector(x: -origin.x, y: base.extent.maxY + origin.y), forKey: kCIInputCenterKey)
        filter.setValue(block, forKey: kCIInputScaleKey)
        guard let output = filter.outputImage else { return nil }
        return context.createCGImage(output, from: base.extent, format: .RGBA8, colorSpace: space)
    }

    /// The context is in top-left crop pixels. Clip *after* choosing the grid
    /// from the original capture. Replacement includes alpha, even when zero.
    func draw(rect: CGRect, block: Int, offset: CGPoint, in context: CGContext) -> Bool {
        guard context.boundingBoxOfClipPath.intersects(rect) else { return true }
        context.saveGState()
        defer { context.restoreGState() }
        context.setShouldAntialias(false)
        context.clip(to: rect)
        context.setBlendMode(.copy)
        guard let grid = grid(for: block) else {
            // Obscure a failed preview. Export additionally rejects the whole frame.
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(rect)
            return false
        }
        let size = CGSize(width: grid.width, height: grid.height)
        context.interpolationQuality = .none
        context.translateBy(x: -offset.x, y: size.height - offset.y)
        context.scaleBy(x: 1, y: -1)
        context.draw(grid, in: CGRect(origin: .zero, size: size))
        return true
    }
}
