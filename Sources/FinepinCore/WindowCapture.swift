import CoreGraphics

/// Identifies where the bounds used for a window shadow came from.
///
/// A composition plan must retain this provenance because a zero inset is a
/// valid result for a window without a visible shadow, but it is not evidence
/// that a capture adapter included the native shadow.
enum FinepinWindowShadowSource: Equatable {
    case nativeCapture
    case explicit
    case none
}

/// Insets between a window's content frame and the frame of the image that
/// includes its native shadow. Values are expressed in screen points.
struct FinepinWindowShadowInsets: Equatable {
    let top: CGFloat
    let leading: CGFloat
    let bottom: CGFloat
    let trailing: CGFloat

    static let zero = Self(uncheckedTop: 0, leading: 0, bottom: 0, trailing: 0)

    private init(uncheckedTop top: CGFloat, leading: CGFloat, bottom: CGFloat, trailing: CGFloat) {
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }

    init(top: CGFloat = 0, leading: CGFloat = 0, bottom: CGFloat = 0, trailing: CGFloat = 0) throws {
        let values = [top, leading, bottom, trailing]
        guard values.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            throw FinepinWindowCapturePlan.Error.invalidShadowInsets
        }
        self.init(uncheckedTop: top, leading: leading, bottom: bottom, trailing: trailing)
    }

    init(contentFrame: CGRect, renderedFrame: CGRect) throws {
        guard contentFrame.isFinite, renderedFrame.isFinite,
              !contentFrame.isNull, !renderedFrame.isNull,
              contentFrame.width > 0, contentFrame.height > 0,
              renderedFrame.width > 0, renderedFrame.height > 0,
              renderedFrame.minX <= contentFrame.minX,
              renderedFrame.minY <= contentFrame.minY,
              renderedFrame.maxX >= contentFrame.maxX,
              renderedFrame.maxY >= contentFrame.maxY else {
            throw FinepinWindowCapturePlan.Error.invalidRenderedBounds
        }
        try self.init(top: renderedFrame.maxY - contentFrame.maxY,
                      leading: contentFrame.minX - renderedFrame.minX,
                      bottom: contentFrame.minY - renderedFrame.minY,
                      trailing: renderedFrame.maxX - contentFrame.maxX)
    }
}

/// A pixel extent used for source images and the final composed canvas.
struct FinepinPixelSize: Equatable {
    let width: Int
    let height: Int

    // Apply the stitcher's 24k side / 40 MP raster budget in both
    // orientations, including 64-byte row alignment for BGRA scratch space.
    static let maxSide = 24_000
    static let maxBytes = 40_000_000 * 4

    static func fits(width: Int, height: Int, bytesPerRow: Int? = nil) -> Bool {
        guard (1...maxSide).contains(width), (1...maxSide).contains(height) else { return false }
        let stride = (width * 4 + 63) & ~63
        let actualStride = bytesPerRow ?? stride
        return actualStride >= width * 4 && max(stride, actualStride) <= maxBytes / height
    }

    init(width: Int, height: Int) throws {
        guard Self.fits(width: width, height: height) else {
            throw FinepinWindowCapturePlan.Error.invalidPixelSize
        }
        self.width = width
        self.height = height
    }
}

/// Aggregate budget for cached group images and the composition canvas.
/// Match MosaicSource's raster cache ceiling. Each surface is also subject
/// to the smaller FinepinPixelSize limit. Copies model temporary reservations.
struct WindowRasterBudget: Sendable {
    private(set) var remaining = 192 * 1024 * 1024

    mutating func reserve(rowBytes: Int, rows: Int) throws {
        guard rowBytes > 0, rows > 0, rowBytes <= remaining / rows else {
            throw FinepinWindowCapturePlan.Error.invalidPixelSize
        }
        remaining -= rowBytes * rows
    }

    mutating func reserve(_ size: FinepinPixelSize) throws {
        try reserve(rowBytes: (size.width * 4 + 63) & ~63, rows: size.height)
    }

    mutating func reserve(_ image: CGImage) throws {
        guard FinepinPixelSize.fits(width: image.width, height: image.height, bytesPerRow: image.bytesPerRow) else {
            throw FinepinWindowCapturePlan.Error.invalidPixelSize
        }
        try reserve(rowBytes: max((image.width * 4 + 63) & ~63, image.bytesPerRow), rows: image.height)
    }
}

/// A window frozen at the time the capture picker was opened.
/// `contentFrame` and `renderedFrame` use the global screen point coordinate
/// space. `renderedFrame` must come from the capture adapter's complete image
/// bounds, so native shadow provenance is kept separate from hit-test bounds.
struct FinepinWindowCaptureWindow: Equatable {
    let id: UInt32
    let contentFrame: CGRect
    let renderedFrame: CGRect
    let shadowInsets: FinepinWindowShadowInsets
    let shadowSource: FinepinWindowShadowSource
    let screenIdentifier: String
    let backingScale: CGFloat

    init(id: UInt32,
         contentFrame: CGRect,
         renderedFrame: CGRect,
         screenIdentifier: String,
         backingScale: CGFloat,
         shadowSource: FinepinWindowShadowSource = .nativeCapture) throws {
        guard id != 0,
              contentFrame.isFinite,
              contentFrame.width > 0, contentFrame.height > 0 else {
            throw FinepinWindowCapturePlan.Error.invalidWindowBounds(id)
        }
        guard !screenIdentifier.isEmpty, backingScale.isFinite, backingScale > 0 else {
            throw FinepinWindowCapturePlan.Error.invalidScreenMetadata(id)
        }
        self.id = id
        self.contentFrame = contentFrame
        self.renderedFrame = renderedFrame
        self.shadowInsets = try FinepinWindowShadowInsets(contentFrame: contentFrame,
                                                           renderedFrame: renderedFrame)
        self.shadowSource = shadowSource
        self.screenIdentifier = screenIdentifier
        self.backingScale = backingScale
    }

    /// Convenience initializer for a provider that has already measured the
    /// shadow margins. New capture adapters should prefer the rendered-frame
    /// initializer so the native image bounds remain auditable.
    init(id: UInt32,
         contentFrame: CGRect,
         shadowInsets: FinepinWindowShadowInsets = .zero,
         screenIdentifier: String = "unknown",
         backingScale: CGFloat = 1,
         shadowSource: FinepinWindowShadowSource = .explicit) throws {
        let renderedFrame = CGRect(x: contentFrame.minX - shadowInsets.leading,
                                   y: contentFrame.minY - shadowInsets.bottom,
                                   width: contentFrame.width + shadowInsets.leading + shadowInsets.trailing,
                                   height: contentFrame.height + shadowInsets.top + shadowInsets.bottom)
        try self.init(id: id,
                      contentFrame: contentFrame,
                      renderedFrame: renderedFrame,
                      screenIdentifier: screenIdentifier,
                      backingScale: backingScale,
                      shadowSource: shadowSource)
    }
}

/// Placement of one complete window image in the composed canvas.
struct FinepinWindowCapturePlacement: Equatable {
    let id: UInt32
    let contentFrame: CGRect
    let renderedFrame: CGRect
    let canvasOrigin: CGPoint
    let pixelFrame: CGRect
    let sourcePixelSize: FinepinPixelSize
    let screenIdentifier: String
    let sourceScale: CGFloat
}

/// A validated, back-to-front plan for composing one or more complete windows.
/// The caller supplies windows in back-to-front order from the frozen window list.
struct FinepinWindowCapturePlan: Equatable {
    enum Error: Swift.Error, Equatable {
        case emptySelection
        case duplicateWindowID(UInt32)
        case missingWindowMetadata(UInt32)
        case closedWindow(UInt32)
        case invalidWindowBounds(UInt32)
        case invalidRenderedBounds
        case invalidShadowInsets
        case invalidScreenMetadata(UInt32)
        case invalidPixelSize
    }

    /// The opaque background required between selected windows and beneath shadows.
    static let backgroundSRGBHex = "#FFFFFF"
    static let backgroundSRGBComponents = (red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)

    /// Both native single-window captures and region-selected groups retain
    /// their shadow pixels over the same opaque sRGB background.
    static func makeCanvas(width: Int, height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let color = backgroundSRGBComponents
        context.setFillColor(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }

    func compose(_ images: [UInt32: CGImage]) -> CGImage? {
        guard let context = Self.makeCanvas(width: canvasPixelSize.width, height: canvasPixelSize.height) else {
            return nil
        }
        for placement in placements {
            guard let image = images[placement.id],
                  image.width == placement.sourcePixelSize.width,
                  image.height == placement.sourcePixelSize.height else { return nil }
            context.draw(image, in: placement.pixelFrame)
        }
        return context.makeImage()
    }

    let windowsBackToFront: [FinepinWindowCaptureWindow]
    let canvasBounds: CGRect
    let outputScale: CGFloat
    let canvasPixelSize: FinepinPixelSize
    let placements: [FinepinWindowCapturePlacement]

    init(windowsBackToFront: [FinepinWindowCaptureWindow],
         selectedIDs: Set<UInt32>,
         availableWindowIDs: Set<UInt32>? = nil) throws {
        guard !selectedIDs.isEmpty else { throw Error.emptySelection }

        var seen = Set<UInt32>()
        for window in windowsBackToFront where !seen.insert(window.id).inserted {
            throw Error.duplicateWindowID(window.id)
        }

        let metadataIDs = Set(windowsBackToFront.map(\.id))
        for id in selectedIDs where !metadataIDs.contains(id) {
            throw Error.missingWindowMetadata(id)
        }
        if let availableWindowIDs {
            for id in selectedIDs where !availableWindowIDs.contains(id) {
                throw Error.closedWindow(id)
            }
        }

        let selected = windowsBackToFront.filter { selectedIDs.contains($0.id) }
        guard selected.count == selectedIDs.count else {
            throw Error.missingWindowMetadata(selectedIDs.subtracting(metadataIDs).first ?? 0)
        }
        guard selected.allSatisfy({ !$0.screenIdentifier.isEmpty && $0.backingScale.isFinite && $0.backingScale > 0 }) else {
            let invalid = selected.first(where: {
                $0.screenIdentifier.isEmpty || !$0.backingScale.isFinite || $0.backingScale <= 0
            })
            throw Error.invalidScreenMetadata(invalid?.id ?? 0)
        }

        let canvas = selected.map(\.renderedFrame).reduce(CGRect.null) { $0.union($1) }
        guard canvas.isFinite, !canvas.isNull, canvas.width > 0, canvas.height > 0 else {
            throw Error.invalidWindowBounds(selected[0].id)
        }
        let scale = selected.map(\.backingScale).max() ?? 1
        guard let pixelWidth = Int(exactly: ceil(canvas.width * scale)),
              let pixelHeight = Int(exactly: ceil(canvas.height * scale)) else {
            throw Error.invalidPixelSize
        }
        let pixelSize = try FinepinPixelSize(width: pixelWidth, height: pixelHeight)

        // Reject even overlapping windows when the minimum storage for
        // the layers plus their output would exceed the group budget.
        var minimum = WindowRasterBudget()
        if selected.count > 1 { try minimum.reserve(pixelSize) }
        self.windowsBackToFront = selected
        self.canvasBounds = canvas
        self.outputScale = scale
        self.canvasPixelSize = pixelSize
        self.placements = try selected.map { window in
            let origin = CGPoint(x: window.renderedFrame.minX - canvas.minX,
                                 y: window.renderedFrame.minY - canvas.minY)
            let pixelMinX = floor(origin.x * scale)
            let pixelMinY = floor(origin.y * scale)
            // Snap the origin independently. Rounding both edges outward
            // can resample a native image by one pixel at fractional origins.
            guard let sourceWidth = Int(exactly: ceil(window.renderedFrame.width * window.backingScale)),
                  let sourceHeight = Int(exactly: ceil(window.renderedFrame.height * window.backingScale)) else {
                throw Error.invalidPixelSize
            }
            let source = try FinepinPixelSize(width: sourceWidth, height: sourceHeight)
            if selected.count > 1 { try minimum.reserve(source) }
            return FinepinWindowCapturePlacement(
                id: window.id,
                contentFrame: window.contentFrame,
                renderedFrame: window.renderedFrame,
                canvasOrigin: origin,
                pixelFrame: CGRect(x: pixelMinX,
                                   y: pixelMinY,
                                   width: ceil(window.renderedFrame.width * scale),
                                   height: ceil(window.renderedFrame.height * scale)),
                sourcePixelSize: source,
                screenIdentifier: window.screenIdentifier,
                sourceScale: window.backingScale)
        }
    }
}

private extension CGRect {
    var isFinite: Bool {
        origin.x.isFinite && origin.y.isFinite && size.width.isFinite && size.height.isFinite
    }
}
