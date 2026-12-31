import ScreenCaptureKit

enum NativeWindowCapture {
    // Stream attachments and pixels must describe the same complete frame.
    // SCScreenshotManager's sample buffer can omit these attachments.
    struct Geometry: Sendable {
        let contentRect: CGRect
        let contentScale: CGFloat
        let scaleFactor: CGFloat

        init?(_ info: [SCStreamFrameInfo: Any]) {
            guard let content = info[.contentRect],
                  let contentScale = info[.contentScale] as? NSNumber,
                  let scaleFactor = info[.scaleFactor] as? NSNumber else { return nil }
            if let rect = content as? CGRect {
                contentRect = rect
            } else if let dictionary = content as? [String: Any],
                      let rect = CGRect(dictionaryRepresentation: dictionary as CFDictionary) {
                contentRect = rect
            } else { return nil }
            self.contentScale = CGFloat(contentScale.doubleValue)
            self.scaleFactor = CGFloat(scaleFactor.doubleValue)
        }
    }

    static func configuration(for size: FinepinPixelSize) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.scalesToFit = false
        // Request sRGB directly. Defaulting to the display profile introduces
        // another quantization step before the final sRGB composition.
        config.colorSpaceName = CGColorSpace.sRGB
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.backgroundColor = CGColor.clear
        // The first surface is a capacity estimate only. The stream reports
        // the actual extent and whether the frame still had to be shrunk.
        // The input has already passed the dimension limit. Reduce only
        // unused headroom for large windows, never the native target itself.
        var extra = max(1, min(size.width, size.height) / 4)
        while extra > 0 && !FinepinPixelSize.fits(width: size.width + extra, height: size.height + extra) {
            extra /= 2
        }
        config.width = size.width + extra
        config.height = size.height + extra
        if #available(macOS 14, *) {
            config.preservesAspectRatio = true
            config.ignoreShadowsSingleWindow = false
            config.ignoreGlobalClipSingleWindow = true
            config.shouldBeOpaque = false
        }
        return config
    }

    // CGImage.cropping can retain the entire source provider. Charge the
    // original raster before cropping, not the returned subimage's height.
    struct Layer: Sendable {
        let image: CGImage
        let backingBytes: Int

        init(_ surface: CGImage, crop: CGRect? = nil, budget: WindowRasterBudget? = nil) throws {
            if var available = budget {
                let initial = available.remaining
                try available.reserve(surface)
                backingBytes = initial - available.remaining
            } else {
                backingBytes = 0 // Single-window output is not cached.
            }
            if let crop {
                guard let cropped = surface.cropping(to: crop) else {
                    throw FinepinWindowCapturePlan.Error.invalidRenderedBounds
                }
                image = cropped
            } else {
                image = surface
            }
        }
    }

    @MainActor
    static func capture(size: FinepinPixelSize, scale: CGFloat, budget: WindowRasterBudget? = nil,
                        take: (SCStreamConfiguration) async throws -> SingleFrameOutput.Sample) async throws -> Layer {
        guard (1...4).contains(scale) else { throw FinepinWindowCapturePlan.Error.invalidRenderedBounds }
        let config = configuration(for: size)
        for attempt in 0...1 {
            try Task.checkCancellation()
            if var preflight = budget {
                try preflight.reserve(FinepinPixelSize(width: config.width, height: config.height))
            }
            let frame = try await take(config)
            try Task.checkCancellation()
            guard let geometry = frame.geometry, geometry.scaleFactor == scale,
                  geometry.contentRect.origin.x >= 0, geometry.contentRect.origin.y >= 0,
                  geometry.contentRect.size.width > 0, geometry.contentRect.size.height > 0,
                  geometry.contentScale > 0, geometry.contentScale <= 1,
                  frame.image.width == config.width, frame.image.height == config.height else {
                throw FinepinWindowCapturePlan.Error.invalidRenderedBounds
            }
            // SCStreamFrameInfo.contentRect is in surface points. Convert
            // once to backing pixels. contentScale describes fitting only.
            let rect = geometry.contentRect.applying(CGAffineTransform(scaleX: scale, y: scale))
            if geometry.contentScale < 1, attempt == 0 {
                // Reacquire at full resolution. Never enlarge a downsampled bitmap.
                // Fitted floating-point attachments may exceed the last
                // pixel by a fraction (e.g. 352.000004 on a 352 px surface).
                guard rect.maxX < CGFloat(config.width) + 1, rect.maxY < CGFloat(config.height) + 1,
                      rect.width > CGFloat(config.width) - 1 || rect.height > CGFloat(config.height) - 1,
                      let width = Int(exactly: ceil(rect.width / geometry.contentScale)),
                      let height = Int(exactly: ceil(rect.height / geometry.contentScale)),
                      width >= size.width, height >= size.height,
                      width > config.width || height > config.height else {
                    throw FinepinWindowCapturePlan.Error.invalidPixelSize
                }
                // Check the combined dimensions, not just the two proposed
                // axes. Never pass untrusted metadata straight to ScreenCaptureKit.
                let retry = try FinepinPixelSize(width: max(width, config.width),
                                                height: max(height, config.height))
                config.width = retry.width
                config.height = retry.height
                continue
            }
            // Preserve the entire reported surface, including transparent rows
            // and rounded corners. Alpha is not a proxy for the canvas size.
            let buffer = CGRect(x: 0, y: 0, width: frame.image.width, height: frame.image.height)
            guard geometry.contentScale == 1, rect.integral == rect, buffer.contains(rect),
                  rect.width >= CGFloat(size.width), rect.height >= CGFloat(size.height) else {
                throw FinepinWindowCapturePlan.Error.invalidRenderedBounds
            }
            return try Layer(frame.image, crop: rect, budget: budget)
        }
        throw FinepinWindowCapturePlan.Error.invalidRenderedBounds
    }

    // The dispatcher binds both closures to the same selected window.
    // Keep only one byte/pixel for the first reference while taking the
    // framed sample. The optional second reference must follow that sample.
    #if compiler(>=6.2)
    @concurrent
    #endif
    static func groupLayer(size: FinepinPixelSize, scale: CGFloat, budget: WindowRasterBudget,
                           reference: @MainActor () async throws -> CGImage,
                           framed: @MainActor (WindowRasterBudget) async throws -> Layer) async throws
        -> (layer: Layer, insets: FinepinWindowShadowInsets) {
        guard (1...4).contains(scale) else { throw FinepinWindowCapturePlan.Error.invalidRenderedBounds }
        func mask(_ available: WindowRasterBudget) async throws -> AlphaMask {
            try Task.checkCancellation()
            var scratch = available
            try scratch.reserve(size)
            let image = try await reference()
            try Task.checkCancellation()
            guard image.width == size.width, image.height == size.height else {
                throw FinepinWindowCapturePlan.Error.invalidPixelSize
            }
            var actual = available
            try actual.reserve(image)
            return try AlphaMask(image)
        }
        var scratch = budget
        try scratch.reserve(rowBytes: size.width, rows: size.height)
        let before = try await mask(scratch)
        try Task.checkCancellation()
        let layer = try await framed(scratch)
        try Task.checkCancellation()
        let image = layer.image
        guard image.width >= size.width, image.height >= size.height else {
            throw FinepinWindowCapturePlan.Error.invalidRenderedBounds
        }
        try scratch.reserve(rowBytes: layer.backingBytes, rows: 1)
        if image.width == size.width && image.height == size.height { return (layer, .zero) }
        try scratch.reserve(rowBytes: image.width, rows: image.height)
        let measured = try AlphaMask(image)
        let span = try measured.bounds(atLeast: 255)
        let origin: CGPoint
        if span.size == CGSize(width: size.width, height: size.height) {
            origin = span.origin
        } else {
            try scratch.reserve(rowBytes: size.width, rows: size.height)
            let after = try await mask(scratch)
            try before.requireSameAlpha(as: after)
            origin = try measured.register(before, opaque: span)
        }
        try Task.checkCancellation()
        let insets = try FinepinWindowShadowInsets(top: origin.y / scale, leading: origin.x / scale,
                                                    bottom: (CGFloat(image.height - size.height) - origin.y) / scale,
                                                    trailing: (CGFloat(image.width - size.width) - origin.x) / scale)
        return (layer, insets)
    }

    private struct AlphaMask {
        let context: CGContext
        let bytes: UnsafePointer<UInt8>

        init(_ image: CGImage) throws {
            guard let mask = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                       bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
                                       bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
                  let data = mask.data else { throw FinepinWindowCapturePlan.Error.invalidPixelSize }
            mask.setBlendMode(.copy)
            mask.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            context = mask
            bytes = UnsafePointer(data.assumingMemoryBound(to: UInt8.self))
        }

        // Equal extrema do not exclude a translated or animated reference.
        // Compare every alpha at the same local coordinate; never register
        // the two references against each other to hide a displacement.
        func requireSameAlpha(as other: Self) throws {
            for row in 0..<context.height {
                if row.isMultiple(of: 128) { try Task.checkCancellation() }
                guard memcmp(bytes + row * context.bytesPerRow, other.bytes + row * other.context.bytesPerRow,
                             context.width) == 0 else {
                    throw FinepinWindowCapturePlan.Error.invalidRenderedBounds
                }
            }
        }

        func register(_ plain: Self, opaque: CGRect) throws -> CGPoint {
            // Source-over cannot lower foreground alpha. The reference's
            // highest-alpha pixels must all fit inside this superlevel set.
            // Equal spans on both axes leave exactly one translation, even
            // if no pixel is opaque and the native shadow shows through.
            let peak = try plain.maximum()
            guard peak > 0 else { throw FinepinWindowCapturePlan.Error.invalidRenderedBounds }
            let source = try plain.bounds(atLeast: peak)
            let destination = peak == 255 ? opaque : try bounds(atLeast: peak)
            guard !destination.isNull, destination.size == source.size else {
                throw FinepinWindowCapturePlan.Error.invalidRenderedBounds
            }
            let x = Int(destination.minX - source.minX), y = Int(destination.minY - source.minY)
            guard x >= 0, y >= 0, x + plain.context.width <= context.width,
                  y + plain.context.height <= context.height else {
                throw FinepinWindowCapturePlan.Error.invalidRenderedBounds
            }
            // Extrema alone can also agree after an animation or resize.
            // Check the entire reference against the single candidate.
            for row in 0..<plain.context.height {
                if row.isMultiple(of: 128) { try Task.checkCancellation() }
                let actual = bytes + (y + row) * context.bytesPerRow + x
                let expected = plain.bytes + row * plain.context.bytesPerRow
                if memcmp(actual, expected, plain.context.width) == 0 { continue }
                for column in 0..<plain.context.width where actual[column] < expected[column] {
                    throw FinepinWindowCapturePlan.Error.invalidRenderedBounds
                }
            }
            return CGPoint(x: x, y: y)
        }

        private func maximum() throws -> UInt8 {
            var peak: UInt8 = 0
            for y in 0..<context.height {
                if y.isMultiple(of: 128) { try Task.checkCancellation() }
                let row = bytes + y * context.bytesPerRow
                for x in 0..<context.width where row[x] > peak {
                    peak = row[x]
                    if peak == 255 { return peak }
                }
            }
            return peak
        }

        func bounds(atLeast level: UInt8) throws -> CGRect {
            let w = context.width, h = context.height
            var x0 = w, x1 = -1, y0 = h, y1 = -1
            for y in 0..<h {
                if y.isMultiple(of: 128) { try Task.checkCancellation() }
                let row = bytes + y * context.bytesPerRow
                if level == 255 && memchr(row, 255, w) == nil { continue }
                var left = 0, right = w - 1
                while left < w && row[left] < level { left += 1 }
                guard left < w else { continue }
                while right > left && row[right] < level { right -= 1 }
                x0 = min(x0, left)
                y0 = min(y0, y)
                x1 = max(x1, right)
                y1 = y
            }
            guard x1 >= x0 else { return .null }
            return CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
        }
    }
}
