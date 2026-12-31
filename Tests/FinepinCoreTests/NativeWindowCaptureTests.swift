import ScreenCaptureKit
import Testing
@testable import FinepinCore

@MainActor
struct NativeWindowCaptureTests {
    @Test func independentWindowKeepsNativeFramingWithoutFittingToTheOriginalRect() throws {
        let size = try FinepinPixelSize(width: 480, height: 352)
        let config = NativeWindowCapture.configuration(for: size)
        #expect(!config.showsCursor)
        #expect(!config.scalesToFit)
        #expect(config.colorSpaceName == CGColorSpace.sRGB)
        #expect(config.pixelFormat == kCVPixelFormatType_32BGRA)
        if #available(macOS 14, *) {
            #expect(!config.ignoreShadowsSingleWindow)
            #expect(config.ignoreGlobalClipSingleWindow)
            #expect(!config.shouldBeOpaque)
            // The measured 480 x 352 source needs at least 548 x 420.
            #expect(config.width >= 548)
            #expect(config.height >= 420)
        }
    }

    private func bitmap(_ width: Int, _ height: Int,
                        draw: (UnsafeMutablePointer<UInt32>) -> Void = { _ in }) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: 4 * width, space: space, bitmapInfo: format))
        let data = try #require(context.data).assumingMemoryBound(to: UInt32.self)
        data.update(repeating: 0, count: width * height)
        draw(data)
        return try #require(context.makeImage())
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> UInt32 {
        let crop = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                             bytesPerRow: 4, space: space, bitmapInfo: format))
        context.setBlendMode(.copy)
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return try #require(context.data).load(as: UInt32.self)
    }

    private func sample(_ image: CGImage, rect: CGRect, fit: Double = 1, scale: Double = 1) throws -> SingleFrameOutput.Sample {
        let geometry = try #require(NativeWindowCapture.Geometry([
            .contentRect: rect.dictionaryRepresentation, .contentScale: NSNumber(value: fit),
            .scaleFactor: NSNumber(value: scale)
        ]))
        return SingleFrameOutput.Sample(image: image, geometry: geometry)
    }

    private func measure(_ image: CGImage, size: FinepinPixelSize, scale: CGFloat,
                         reference: @MainActor () async throws -> CGImage) async throws -> FinepinWindowShadowInsets {
        try await NativeWindowCapture.groupLayer(size: size, scale: scale, budget: WindowRasterBudget(),
                                                reference: reference) { budget in
            try NativeWindowCapture.Layer(image, budget: budget)
        }.insets
    }

    @Test func nativeSurfaceKeepsTransparentFirstRowAndOriginalMarkers() async throws {
        let size = try FinepinPixelSize(width: 480, height: 352)
        let result = try await NativeWindowCapture.capture(size: size, scale: 1) { config in
            let w = config.width
            let image = try bitmap(w, config.height) { pixels in
                pixels[w + 34] = 0x01000000
                pixels[26 * w + 34] = 0xff000000
                pixels[377 * w + 513] = 0xffde2544
                pixels[419 * w + 300] = 0x02000000
                pixels[120 * w + 549] = 0xff00ff00
            }
            return try sample(image, rect: CGRect(x: 0, y: 0, width: 548, height: 420))
        }.image
        #expect(result.width == 548 && result.height == 420)
        #expect(try pixel(result, x: 34, y: 0) == 0)
        #expect(try pixel(result, x: 34, y: 1) == 0x01000000)
        #expect(try pixel(result, x: 513, y: 377) == 0xffde2544)
        #expect(try pixel(result, x: 300, y: 419) == 0x02000000)
        let insets = try await measure(result, size: size, scale: 1) {
            try self.bitmap(480, 352) { $0.update(repeating: 0xff000000, count: 480 * 352) }
        }
        #expect(insets == (try FinepinWindowShadowInsets(top: 26, leading: 34, bottom: 42, trailing: 34)))
    }

    @Test func downsampledSourceIsReacquiredAtItsMeasuredNativeSize() async throws {
        let frame = try FinepinPixelSize(width: 40, height: 40)
        var calls = 0
        let result = try await NativeWindowCapture.capture(size: frame, scale: 1) { config in
            calls += 1
            let isRetry = calls == 2
            let w = config.width
            let raw = try bitmap(w, config.height) { pixels in pixels[0] = isRetry ? 0xff123456 : 0xffff0000 }
            return try sample(raw, rect: CGRect(x: 0, y: 0, width: w, height: config.height), fit: isRetry ? 1 : 0.5)
        }.image
        #expect(calls == 2)
        #expect(result.width == 100 && result.height == 100)
        #expect(try pixel(result, x: 0, y: 0) == 0xff123456)
    }

    @Test func missingMetadataAndRepeatedFittingNeverPublishPartialPixels() async throws {
        let size = try FinepinPixelSize(width: 40, height: 40)
        for mode in ["missing", "shrunk", "outside", "wrong-scale"] {
            do {
                _ = try await NativeWindowCapture.capture(size: size, scale: 1) { config in
                    let image = try bitmap(config.width, config.height)
                    if mode == "missing" { return SingleFrameOutput.Sample(image: image, geometry: nil) }
                    let rect = CGRect(x: mode == "outside" ? 1 : 0, y: 0, width: config.width, height: config.height)
                    return try sample(image, rect: rect, fit: mode == "shrunk" ? 0.5 : 1, scale: mode == "wrong-scale" ? 2 : 1)
                }
                Issue.record("Unexpected publish: \(mode)")
            } catch FinepinWindowCapturePlan.Error.invalidRenderedBounds {}
        }
    }

    @Test func retinaTransparentBordersUseUnframedContentAnchor() async throws {
        let size = try FinepinPixelSize(width: 64, height: 48)
        let image = try await NativeWindowCapture.capture(size: size, scale: 2) { config in
            let raw = try bitmap(config.width, config.height) { pixels in
                pixels[0] = 0xffffffff
                pixels[(1 + 5 + 4) * config.width + 2 + 3 + 6] = 0xff000000
                pixels[(1 + 5 + 9) * config.width + 2 + 3 + 11] = 0xffff00ff
            }
            return try sample(raw, rect: CGRect(x: 1, y: 0.5, width: 36, height: 27), scale: 2)
        }.image
        #expect(image.width == 72 && image.height == 54)
        #expect(try pixel(image, x: 0, y: 0) == 0)
        let insets = try await measure(image, size: size, scale: 2) {
            try bitmap(64, 48) { pixels in
                pixels[4 * 64 + 6] = 0xff000000
                pixels[9 * 64 + 11] = 0xffff00ff
            }
        }
        #expect(insets == (try FinepinWindowShadowInsets(top: 2.5, leading: 1.5, bottom: 0.5, trailing: 2.5)))
    }

    @Test func unframedTransparentWindowAddsNoInsets() async throws {
        let size = try FinepinPixelSize(width: 48, height: 32)
        let image = try bitmap(48, 32) { $0[27] = 0x80000000 }
        let insets = try await measure(image, size: size, scale: 1) { image }
        #expect(insets == .zero)
    }

    @Test func frontShadowBlendsWithBackWindowBeforeWhiteBackground() throws {
        let back = try FinepinWindowCaptureWindow(id: 7, contentFrame: CGRect(x: 0, y: 0, width: 7, height: 6))
        let front = try FinepinWindowCaptureWindow(id: 3, contentFrame: CGRect(x: 5, y: 2, width: 3, height: 2),
                                                   shadowInsets: FinepinWindowShadowInsets(top: 1, leading: 1, bottom: 1, trailing: 1))
        let plan = try FinepinWindowCapturePlan(windowsBackToFront: [back, front], selectedIDs: [3, 7])
        let blue = try bitmap(7, 6) { $0.update(repeating: 0xff0000ff, count: 42) }
        let layer = try bitmap(5, 4) { pixels in
            pixels[0] = 0x80000000
            pixels[4] = 0x80000000
            pixels[6] = 0xffff0000
        }
        let image = try #require(plan.compose([7: blue, 3: layer]))
        #expect(image.width == 9 && image.height == 6)
        #expect(try pixel(image, x: 4, y: 1) == 0xff00007f)
        #expect(try pixel(image, x: 8, y: 1) == 0xff7f7f7f)
        #expect(try pixel(image, x: 5, y: 2) == 0xffff0000)
        #expect(try pixel(image, x: 8, y: 5) == 0xffffffff)
        #expect(plan.compose([7: blue]) == nil)
        #expect(plan.compose([7: blue, 3: blue]) == nil)
    }

    @Test func streamSamplePreservesSRGBMarkersAndCompositesFaintNativeAlphaExactly() async throws {
        // The display capture path is not involved. Deliver one programmatic
        // BGRA frame to the real stream receiver and use the same composition.
        let size = try FinepinPixelSize(width: 40, height: 40)
        let markers: [UInt32] = [0xffdc2626, 0xff17b64d, 0xff1755d4, 0xffeebf1b, 0xff2e3847]
        let image = try await NativeWindowCapture.capture(size: size, scale: 1) { config in
            var storage: CVPixelBuffer?
            let code = CVPixelBufferCreate(nil, config.width, config.height, kCVPixelFormatType_32BGRA, nil, &storage)
            try #require(code == kCVReturnSuccess)
            let buffer = try #require(storage)
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
            try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
            do {
                defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
                let data = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt32.self)
                let stride = CVPixelBufferGetBytesPerRow(buffer) / 4
                data.update(repeating: 0, count: stride * config.height)
                for (i, value) in markers.enumerated() { data[6 * stride + 4 + i] = value }
                data[3 * stride + 5] = 0x01000000
                data[4 * stride + 5] = 0xe1000000
            }
            let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            let format = try CMVideoFormatDescription(imageBuffer: buffer)
            let sample = try CMSampleBuffer(imageBuffer: buffer, formatDescription: format, sampleTiming: timing)
            let rect = CGRect(x: 0, y: 0, width: 48, height: 48)
            let info: [SCStreamFrameInfo: Any] = [
                .status: SCFrameStatus.complete.rawValue, .scaleFactor: 1, .contentScale: 1,
                .contentRect: rect.dictionaryRepresentation
            ]
            for (key, value) in info {
                sample.sampleAttachments[0][.init(rawValue: key.rawValue as CFString)] = value
            }
            let output = SingleFrameOutput(width: config.width, height: config.height, window: true)
            return try await output.captureSample(start: { output.receive(sample, of: .screen) }, stop: {})
        }.image
        let canvas = try #require(FinepinWindowCapturePlan.makeCanvas(width: image.width, height: image.height))
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let result = try #require(canvas.makeImage())
        for (i, value) in markers.enumerated() { #expect(try pixel(result, x: 4 + i, y: 6) == value) }
        #expect(try pixel(result, x: 5, y: 2) == 0xffffffff)
        #expect(try pixel(result, x: 5, y: 3) == 0xfffefefe)
        #expect(try pixel(result, x: 5, y: 4) == 0xff1e1e1e)
    }

    @Test func rejectsOversizedSurfacesBeforeAnyIntegerPaddingOrAllocation() throws {
        for (width, height) in [(Int.max, 1), (1, Int.max), (24_001, 1), (1, 24_001),
                                (8_000, 5_001), (1_667, 23_990)] {
            #expect(throws: FinepinWindowCapturePlan.Error.invalidPixelSize) {
                try FinepinPixelSize(width: width, height: height)
            }
        }
        for (width, height) in [(3840, 2160), (7680, 4320), (8192, 4608), (8000, 5000)] {
            let size = try FinepinPixelSize(width: width, height: height)
            let config = NativeWindowCapture.configuration(for: size)
            #expect(config.width >= width && config.height >= height)
            #expect(config.width <= 24_000 && config.height <= 24_000)
            #expect(((config.width * 4 + 63) & ~63) * config.height <= 160_000_000)
        }
        #expect(!FinepinPixelSize.fits(width: 40, height: 40, bytesPerRow: Int.max))
        #expect(!FinepinPixelSize.fits(width: 40, height: 40, bytesPerRow: 1))
        let huge = try FinepinWindowCaptureWindow(id: 3, contentFrame: CGRect(x: 0, y: 0, width: 1e30, height: 4))
        #expect(throws: FinepinWindowCapturePlan.Error.invalidPixelSize) {
            try FinepinWindowCapturePlan(windowsBackToFront: [huge], selectedIDs: [3])
        }
    }

    @Test func unsafeMetadataNeverSchedulesASecondFrame() async throws {
        let size = try FinepinPixelSize(width: 40, height: 40)
        let full = CGRect(x: 0, y: 0, width: 50, height: 50)
        let invalid: [(Double, CGRect)] = [
            (Double.leastNonzeroMagnitude, full), (1e-9, full), (0.002, full), (0.005, full),
            (.nan, full), (.infinity, full), (-1, full), (0, full), (2, full),
            (0.5, full.offsetBy(dx: -1, dy: 0)), (0.5, full.offsetBy(dx: 2, dy: 0)),
            (0.5, CGRect(x: 0, y: 0, width: 1e30, height: 42)),
            (1e-6, CGRect(x: 0, y: 0, width: 0.001, height: 0.001))
        ]
        let raw = try bitmap(50, 50)
        for (fit, rect) in invalid {
            var calls = 0
            do {
                _ = try await NativeWindowCapture.capture(size: size, scale: 1) { _ in
                    calls += 1
                    return try sample(raw, rect: rect, fit: fit)
                }
                Issue.record("Untrusted geometry was published")
            } catch is FinepinWindowCapturePlan.Error {}
            #expect(calls == 1)
        }
        for scale in [CGFloat.nan, .infinity, 0, -1, 5] {
            do {
                _ = try await NativeWindowCapture.capture(size: size, scale: scale) { _ in
                    Issue.record("Invalid scale started a capture")
                    return try sample(raw, rect: full)
                }
                Issue.record("Invalid scale was published")
            } catch is FinepinWindowCapturePlan.Error {}
        }
    }

    @Test func retinaFittedMetadataIsConvertedOnceFromPointsAndNeverStretched() async throws {
        let size = try FinepinPixelSize(width: 80, height: 80)
        var calls = 0
        let result = try await NativeWindowCapture.capture(size: size, scale: 2) { config in
            calls += 1
            let raw = try bitmap(config.width, config.height) { pixels in
                pixels[(config.height - 1) * config.width + config.width - 1] = 0xff2e3847
            }
            if calls == 1 {
                return try sample(raw, rect: CGRect(x: 0, y: 0, width: 50, height: 48), fit: 0.5, scale: 2)
            }
            #expect(config.width == 200 && config.height == 192)
            return try sample(raw, rect: CGRect(x: 0, y: 0, width: 100, height: 96), scale: 2)
        }.image
        #expect(calls == 2)
        #expect(result.width == 200 && result.height == 192)
        #expect(try pixel(result, x: 199, y: 191) == 0xff2e3847)
    }

    @Test func fullyTranslucentContentRegistersAgainstItsActualAlphaNotItsColor() async throws {
        let size = try FinepinPixelSize(width: 50, height: 38)
        let plain = try bitmap(50, 38) { pixels in
            pixels[6 * 50 + 4] = 0xa0000000
            pixels[14 * 50 + 9] = 0x80000700
            pixels[27 * 50 + 43] = 0xa0000000
        }
        let framed = try bitmap(64, 57) { pixels in
            pixels.update(repeating: 0x10000000, count: 64 * 57)
            pixels[(6 + 5) * 64 + 4 + 8] = 0xa5000000
            pixels[(14 + 5) * 64 + 9 + 8] = 0x82000700
            pixels[(27 + 5) * 64 + 43 + 8] = 0xa4000000
        }
        for scale in [CGFloat(1), CGFloat(2)] {
            var references = 0
            let result = try await measure(framed, size: size, scale: scale) {
                references += 1
                return plain
            }
            #expect(references == 2)
            #expect(result.leading == 8 / scale && result.trailing == 6 / scale)
            #expect(result.top == 5 / scale && result.bottom == 14 / scale)
        }
    }

    @Test func ambiguousOrChangedTranslucentReferencesRejectTheGroup() async throws {
        let size = try FinepinPixelSize(width: 40, height: 40)
        for mode in ["empty", "repeated", "changed", "out-of-bounds"] {
            let plain = try bitmap(40, 40) { pixels in
                if mode == "empty" { return }
                pixels[6 * 40 + 12] = 0xb0000000
                pixels[19 * 40 + 26] = 0x70000000
            }
            let framed = try bitmap(70, 70) { pixels in
                pixels.update(repeating: 0x10000000, count: 70 * 70)
                pixels[(mode == "out-of-bounds" ? 0 : 16 * 70 + 25)] = 0xc0000000
                if mode != "changed" { pixels[29 * 70 + 39] = 0x71000000 }
                if mode == "repeated" { pixels[16 * 70 + 26] = 0xc0000000 }
            }
            do {
                _ = try await measure(framed, size: size, scale: 1) { plain }
                Issue.record("Unproven position accepted: \(mode)")
            } catch FinepinWindowCapturePlan.Error.invalidRenderedBounds {}
        }
    }

    @Test func fractionalPlacementDoesNotGrowASecondRetinaRaster() throws {
        let back = try FinepinWindowCaptureWindow(id: 7, contentFrame: CGRect(x: 0, y: 0, width: 12, height: 10))
        let front = try FinepinWindowCaptureWindow(id: 3, contentFrame: CGRect(x: 2.25, y: 3.25, width: 4, height: 4),
                                                   backingScale: 2)
        let plan = try FinepinWindowCapturePlan(windowsBackToFront: [back, front], selectedIDs: [3, 7])
        #expect(plan.placements.map(\.id) == [7, 3])
        #expect(plan.placements[1].pixelFrame == CGRect(x: 4, y: 6, width: 8, height: 8))
        let base = try bitmap(12, 10) { $0.update(repeating: 0xff0000ff, count: 120) }
        let detail = try bitmap(8, 8) { $0[7] = 0xffdc2626 }
        let result = try #require(plan.compose([7: base, 3: detail]))
        #expect(try pixel(result, x: 11, y: 6) == 0xffdc2626)
        #expect(try pixel(result, x: 12, y: 6) == 0xff0000ff)
        #expect(plan.compose([3: detail]) == nil)
    }

    @Test func movedReferenceCannotRepositionCapturedContent() async throws {
        let size = try FinepinPixelSize(width: 50, height: 38)
        let framed = try bitmap(64, 57) { pixels in
            pixels.update(repeating: 0x10000000, count: 64 * 57)
            pixels[(6 + 5) * 64 + 4 + 8] = 0xa5000000
            pixels[(14 + 5) * 64 + 9 + 8] = 0x82000700
            pixels[(27 + 5) * 64 + 43 + 8] = 0xa4000000
        }
        for shift in [4, 0] {
            var trace: [String] = []
            do {
                _ = try await NativeWindowCapture.groupLayer(size: size, scale: 1, budget: WindowRasterBudget()) {
                    let first = trace.isEmpty
                    trace.append("plain")
                    let dx = first ? 0 : shift
                    return try self.bitmap(50, 38) { pixels in
                        pixels[6 * 50 + 4 + dx] = 0xa0000000
                        // Also reject an interior change with identical peak extents.
                        pixels[14 * 50 + 9 + dx] = first || shift != 0 ? 0x80000700 : 0x70000700
                        pixels[27 * 50 + 43 + dx] = 0xa0000000
                    }
                } framed: { budget in
                    trace.append("framed")
                    return try NativeWindowCapture.Layer(framed, budget: budget)
                }
                Issue.record("Changed alpha reference accepted")
            } catch FinepinWindowCapturePlan.Error.invalidRenderedBounds {}
            #expect(trace == ["plain", "framed", "plain"])
        }
    }

    @Test func overlappingWindowsStillConsumeSeparateStorage() throws {
        let windows = try (1...6).map {
            try FinepinWindowCaptureWindow(id: UInt32($0), contentFrame: CGRect(x: 0, y: 0, width: 3840, height: 2160))
        }
        do {
            _ = try FinepinWindowCapturePlan(windowsBackToFront: windows, selectedIDs: Set(windows.map(\.id)))
            Issue.record("Accepted 6 overlapping UHD layers plus canvas, minimum 232243200 bytes")
        } catch FinepinWindowCapturePlan.Error.invalidPixelSize {}
    }

    @Test func backingAndCanvasMustFitTogetherWithoutOverflow() throws {
        let raw = try bitmap(160, 128)
        let frame = try NativeWindowCapture.Layer(raw, crop: CGRect(x: 8, y: 8, width: 40, height: 40),
                                                  budget: WindowRasterBudget())
        #expect(frame.backingBytes == 160 * 128 * 4)
        var budget = WindowRasterBudget()
        let canvas = try FinepinPixelSize(width: 48, height: 40)
        try budget.reserve(rowBytes: budget.remaining - frame.backingBytes - 48 * 40 * 4 + 1, rows: 1)
        try budget.reserve(rowBytes: frame.backingBytes, rows: 1)
        let remaining = budget.remaining
        #expect(throws: FinepinWindowCapturePlan.Error.invalidPixelSize) { try budget.reserve(canvas) }
        #expect(throws: FinepinWindowCapturePlan.Error.invalidPixelSize) {
            try budget.reserve(rowBytes: Int.max, rows: Int.max)
        }
        #expect(budget.remaining == remaining)
        try budget.reserve(rowBytes: remaining, rows: 1)
        #expect(budget.remaining == 0)
    }

    @Test func groupChecksBeforeFirstTakeAndBeforeLargerRetry() async throws {
        let size = try FinepinPixelSize(width: 40, height: 40)
        for allowance in [1, 12_800] {
            var budget = WindowRasterBudget()
            try budget.reserve(rowBytes: budget.remaining - allowance, rows: 1)
            var calls = 0
            do {
                _ = try await NativeWindowCapture.capture(size: size, scale: 1, budget: budget) { config in
                    calls += 1
                    return try sample(bitmap(config.width, config.height),
                                      rect: CGRect(x: 0, y: 0, width: 50, height: 50), fit: 0.5)
                }
                Issue.record("Oversized capture was published")
            } catch FinepinWindowCapturePlan.Error.invalidPixelSize {}
            #expect(calls == (allowance == 1 ? 0 : 1))
        }
    }

    @Test func cancellationAndLateOrTimedOutReferenceNeverPublishALayer() async throws {
        let size = try FinepinPixelSize(width: 40, height: 40)
        let plain = try bitmap(40, 40) { $0[0] = 0x80000000 }
        let framed = try bitmap(48, 48) { $0[4 * 48 + 4] = 0x80000000 }
        for phase in ["before", "framed", "after", "timeout"] {
            var calls: [String] = []
            let result = await Task { @MainActor in
                try await NativeWindowCapture.groupLayer(size: size, scale: 1, budget: WindowRasterBudget()) {
                    let step = calls.isEmpty ? "before" : "after"
                    calls.append(step)
                    if phase == "timeout", step == "after" { throw SingleFrameOutput.Failure.timedOut }
                    if phase == step { withUnsafeCurrentTask { $0?.cancel() } }
                    return plain
                } framed: { budget in
                    calls.append("framed")
                    if phase == "framed" { withUnsafeCurrentTask { $0?.cancel() } }
                    return try NativeWindowCapture.Layer(framed, budget: budget)
                }
            }.result
            if phase == "timeout" {
                #expect(throws: SingleFrameOutput.Failure.timedOut) { try result.get() }
            } else {
                #expect(throws: CancellationError.self) { try result.get() }
            }
            #expect(calls.count == (phase == "before" ? 1 : phase == "framed" ? 2 : 3))
        }
    }
}
