import CoreImage
import ScreenCaptureKit
import os

/// One output per snapshot. The serial sample queue can deliver the first
/// frame before startCapture returns, or race a terminal delegate callback.
final class SingleFrameOutput: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    enum Failure: Error { case timedOut, stopped, invalidFrame }

    private typealias Frame = Result<CGImage, any Error>
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private let frames = AsyncStream<Frame>.makeStream(bufferingPolicy: .bufferingOldest(1))
    private let closed = OSAllocatedUnfairLock(initialState: false)
    private let width: Int
    private let height: Int

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    @MainActor
    func capture(timeout: Duration = .seconds(5),
                 start: @escaping @MainActor () async throws -> Void,
                 stop: @escaping @MainActor () async throws -> Void) async throws -> CGImage {
        try Task.checkCancellation()
        let result = AsyncStream<Frame>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let timer = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            result.continuation.yield(.failure(Failure.timedOut))
        }
        defer {
            timer.cancel()
            result.continuation.finish()
            closed.withLock { $0 = true }
            frames.continuation.finish()
        }

        // The SDK's start and stop calls need not respond to cancellation.
        // Closing frames releases this worker even after a late successful
        // start. Only this worker stops the stream, including on frame errors.
        Task { [frames, closed] in
            guard !closed.withLock({ $0 }) else { return }
            do {
                try await start()
                var iterator = frames.stream.makeAsyncIterator()
                let frame = await iterator.next()
                try await stop()
                if let frame { result.continuation.yield(frame) }
            } catch {
                result.continuation.yield(.failure(error))
            }
        }
        var iterator = result.stream.makeAsyncIterator()
        let response = await iterator.next()
        try Task.checkCancellation()
        guard let response else { throw Failure.stopped }
        return try response.get()
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        finish(.failure(error))
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        receive(buffer, of: type)
    }

    func receive(_ buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !closed.withLock({ $0 }), buffer.isValid,
              let items = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]], let raw = items.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return }
        if status == .stopped { finish(.failure(Failure.stopped)); return }
        guard status == .complete, buffer.dataReadiness == .ready, let pixels = buffer.imageBuffer else { return }
        guard CVPixelBufferGetWidth(pixels) == width, CVPixelBufferGetHeight(pixels) == height,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            finish(.failure(Failure.invalidFrame))
            return
        }
        let source = CIImage(cvPixelBuffer: pixels)
        guard let image = Self.context.createCGImage(source, from: source.extent, format: .RGBA8,
                                                     colorSpace: space, deferred: false) else {
            finish(.failure(Failure.invalidFrame))
            return
        }
        finish(.success(image))
    }

    private func finish(_ frame: Frame) {
        let first = closed.withLock { closed in
            guard !closed else { return false }
            closed = true
            return true
        }
        if first { frames.continuation.yield(frame) }
    }
}
