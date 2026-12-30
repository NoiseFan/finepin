import ScreenCaptureKit
import Testing
@testable import FinepinCore

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SingleFrameOutputTests {
    private typealias Failure = SingleFrameOutput.Failure
    private enum Fault: Error { case start, stop }

    // Opaque black or white BGRA pixels. No stream, display or window.
    private func fill(_ pixels: CVPixelBuffer, white: Bool) throws {
        try #require(CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(pixels))
        let count = CVPixelBufferGetBytesPerRow(pixels) * CVPixelBufferGetHeight(pixels) / 4
        base.assumingMemoryBound(to: UInt32.self).update(repeating: white ? 0xffffffff : 0xff000000, count: count)
    }

    private func sample(_ status: SCFrameStatus?, white: Bool = false) throws -> CMSampleBuffer {
        var storage: CVPixelBuffer?
        let code = CVPixelBufferCreate(nil, 16, 12, kCVPixelFormatType_32BGRA, nil, &storage)
        try #require(code == kCVReturnSuccess)
        let pixels = try #require(storage)
        try fill(pixels, white: white)
        let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        let format = try CMVideoFormatDescription(imageBuffer: pixels)
        let buffer = try CMSampleBuffer(imageBuffer: pixels, formatDescription: format, sampleTiming: timing)
        if let status {
            let key = SCStreamFrameInfo.status.rawValue as CFString
            buffer.sampleAttachments[0][.init(rawValue: key)] = status.rawValue
        }
        return buffer
    }

    @Test func onlyTheFirstCompleteScreenFrameSurvivesStartup() async throws {
        let output = SingleFrameOutput(width: 16, height: 12)
        var stops = 0
        let image = try await output.capture(start: {
            output.receive(try sample(.complete), of: .audio)
            for status: SCFrameStatus? in [nil, .started, .idle, .blank, .suspended] {
                output.receive(try sample(status), of: .screen)
            }
            let invalid = try sample(.complete)
            try invalid.invalidate()
            output.receive(invalid, of: .screen)
            output.receive(try sample(.complete, white: true), of: .screen)
            output.receive(try sample(.complete), of: .screen)
            output.receive(try sample(.stopped), of: .screen)
        }, stop: { stops += 1 })
        #expect(stops == 1)
        #expect(image.width == 16 && image.height == 12)
        #expect(MosaicReference.pixels(image).allSatisfy { $0 == 0xffffffff })
    }

    @Test func wrongDimensionsAndStoppedFramesFailAndStopExactlyOnce() async throws {
        for status in [SCFrameStatus.complete, .stopped] {
            let output = SingleFrameOutput(width: 12, height: 16)
            var stops = 0
            let result = await Task {
                try await output.capture(start: {
                    output.receive(try sample(status), of: .screen)
                    output.receive(try sample(.complete), of: .screen)
                }, stop: { stops += 1 })
            }.result
            #expect(throws: status == .complete ? Failure.invalidFrame : Failure.stopped) { try result.get() }
            #expect(stops == 1)
        }
    }

    @Test func startAndStopErrorsCannotPublishABufferedImage() async {
        for fault in [Fault.start, .stop] {
            let output = SingleFrameOutput(width: 16, height: 12)
            var stops = 0
            let result = await Task {
                try await output.capture(start: {
                    output.receive(try sample(.complete), of: .screen)
                    if fault == .start { throw fault }
                }, stop: {
                    stops += 1
                    throw Fault.stop
                })
            }.result
            #expect(throws: fault) { try result.get() }
            #expect(stops == (fault == .start ? 0 : 1))
        }
    }

    @MainActor
    private final class Signal {
        private let pair = AsyncStream<Void>.makeStream()
        func send() { pair.continuation.yield() }
        func wait() async { for await _ in pair.stream { return } }
    }

    @Test func aFrameAfterStartupIsIndependentOfTheReusedSurface() async throws {
        let output = SingleFrameOutput(width: 16, height: 12)
        let started = Signal()
        let buffer = try sample(.complete, white: true)
        let pixels = try #require(buffer.imageBuffer)
        let task = Task {
            try await output.capture(start: { started.send() }, stop: { try fill(pixels, white: false) })
        }
        await started.wait()
        output.receive(buffer, of: .screen)
        let image = try await task.value
        #expect(MosaicReference.pixels(image).allSatisfy { $0 == 0xffffffff })
    }

    @Test(arguments: [false, true], [false, true])
    func cancelOrTimeOutDuringStartupAndWhileWaiting(cancel: Bool, delayStart: Bool) async throws {
        let output = SingleFrameOutput(width: 16, height: 12)
        let started = Signal(), release = Signal(), stopped = Signal()
        var stops = 0
        let task = Task {
            try await output.capture(timeout: cancel ? .seconds(5) : .milliseconds(50), start: {
                output.receive(try sample(.idle), of: .screen)
                started.send()
                if delayStart { await release.wait() }
            }, stop: {
                stops += 1
                stopped.send()
            })
        }
        await started.wait()
        if cancel { task.cancel() }
        let result = await task.result
        if cancel {
            #expect(throws: CancellationError.self) { try result.get() }
        } else {
            #expect(throws: Failure.timedOut) { try result.get() }
        }
        if delayStart { #expect(stops == 0) }
        output.receive(try sample(.complete), of: .screen)
        release.send()
        await stopped.wait()
        #expect(stops == 1)
    }

    @Test func cancellationBeforeCaptureNeverStarts() async {
        let output = SingleFrameOutput(width: 16, height: 12)
        var starts = 0
        let task = Task {
            try await output.capture(start: { starts += 1 }, stop: { Issue.record("Unexpected stop") })
        }
        task.cancel()
        let result = await task.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(starts == 0)
    }

    @Test func aStalledStopCannotHoldTheCallerOrPublishAnImage() async {
        let output = SingleFrameOutput(width: 16, height: 12)
        let release = Signal(), finished = Signal()
        var stops = 0
        let result = await Task {
            try await output.capture(timeout: .milliseconds(50), start: {
                output.receive(try sample(.complete), of: .screen)
            }, stop: {
                stops += 1
                await release.wait()
                finished.send()
            })
        }.result
        #expect(throws: Failure.timedOut) { try result.get() }
        release.send()
        await finished.wait()
        #expect(stops == 1)
    }
}
