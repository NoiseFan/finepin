import Foundation
@preconcurrency import CoreMedia
@preconcurrency import ScreenCaptureKit

// A single-use geometry stream for the already verified independent window.
// No image buffer escapes the delegate. Pixels come from two later screenshots.
@available(macOS 14.4, *)
final class NativeShadowGeometry: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    private enum Event: Sendable {
        case started
        case frame(CGRect)
        case failure(String)
        case timeout
    }

    private let expected: CGRect
    private let width: Int
    private let height: Int
    private let events = AsyncStream<Event>.makeStream()

    init(expected: CGRect, width: Int, height: Int) {
        self.expected = expected
        self.width = width
        self.height = height
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        events.continuation.yield(.failure("delegate-stop code=\((error as NSError).code)"))
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        func fail(_ message: String) { events.continuation.yield(.failure(message)) }
        guard sample.isValid else { return fail("invalid-sample") }
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first else { return fail("missing-attachments") }
        guard let status = (info[.status] as? NSNumber)?.intValue else { return fail("missing-status") }
        if status == SCFrameStatus.started.rawValue || status == SCFrameStatus.idle.rawValue { return }
        guard status == SCFrameStatus.complete.rawValue else { return fail("unexpected-status actual=\(status)") }
        guard let surface = sample.imageBuffer else { return fail("missing-buffer") }
        let format = CVPixelBufferGetPixelFormatType(surface)
        let w = CVPixelBufferGetWidth(surface), h = CVPixelBufferGetHeight(surface)
        guard format == kCVPixelFormatType_32BGRA else { return fail("expected=BGRA actual=\(format)") }
        guard w == width, h == height else { return fail("expected=\(width)x\(height) actual=\(w)x\(h)") }

        func rect(_ key: SCStreamFrameInfo) -> CGRect? {
            guard let dict = info[key] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: dict)
        }
        guard let content = rect(.contentRect) else { return fail("missing-contentRect") }
        guard let bounds = rect(.boundingRect) else { return fail("missing-boundingRect") }
        guard let screen = rect(.screenRect) else { return fail("missing-screenRect") }
        guard let factor = (info[.scaleFactor] as? NSNumber)?.doubleValue else { return fail("missing-scaleFactor") }
        guard let scale = (info[.contentScale] as? NSNumber)?.doubleValue else { return fail("missing-contentScale") }
        let detail = "content=\(content) bounds=\(bounds) screen=\(screen) factor=\(factor) scale=\(scale) surface=\(w)x\(h)"
        guard factor == 1, scale == 1 else { return fail("scaled \(detail)") }
        guard screen == expected else { return fail("wrong-window expected=\(expected) \(detail)") }
        guard content == content.integral, content == bounds else { return fail("inconsistent-bounds \(detail)") }
        guard content.width > expected.width, content.height > expected.height,
              content.width < CGFloat(width), content.height < CGFloat(height),
              CGRect(x: 0, y: 0, width: width, height: height).contains(content) else {
            return fail("unverified-native-extent \(detail)")
        }
        events.continuation.yield(.frame(content))
    }

    @MainActor
    func measure(filter: SCContentFilter, config: SCStreamConfiguration) async throws -> CGRect {
        try Task.checkCancellation()
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "finepin.reference.geometry"))
        } catch {
            events.continuation.finish()
            throw RunnerError.desktopBlocked("shadow-stream attach code=\((error as NSError).code)")
        }

        // Every path after registration converges here, including failed or
        // stalled startup, delegate errors, timeout and parent cancellation.
        let outcome: Result<CGRect, Error>
        do { outcome = .success(try await firstFrame(stream)) }
        catch { outcome = .failure(error) }
        events.continuation.finish()

        // The waiter must survive parent cancellation to observe stop completion.
        let cleanup = await Task { @MainActor in await self.stopAndDetach(stream) }.value
        if let cleanup {
            fputs("CLEANUP_FAILED shadow-stream \(cleanup)\n", stderr)
            if case .failure(let original) = outcome { throw original }
            throw RunnerError.desktopBlocked("shadow-stream cleanup \(cleanup)")
        }
        print("CLEANUP_PASS shadow-stream stopped=true detached=true")
        try Task.checkCancellation()
        return try outcome.get()
    }

    @MainActor
    private func firstFrame(_ stream: SCStream) async throws -> CGRect {
        let sink = events.continuation
        let timer = Task {
            try await Task.sleep(for: .seconds(4))
            sink.yield(.timeout)
        }
        defer { timer.cancel() }
        requestStart(stream, sink)
        var started = false
        var first: CGRect?
        for await event in events.stream {
            try Task.checkCancellation()
            switch event {
            case .started: started = true
            case .frame(let extent):
                if first == nil { first = extent }
            case .failure(let detail): throw RunnerError.desktopBlocked("shadow-stream \(detail)")
            case .timeout:
                throw RunnerError.desktopBlocked("shadow-stream timeout started=\(started) completeFrame=\(first != nil)")
            }
            if started, let first {
                print("REFERENCE_METADATA stream=true complete=true content=\(first) bounding=\(first) screen=\(expected) factor=1 scale=1 surface=\(width)x\(height)")
                return first
            }
        }
        throw RunnerError.desktopBlocked("shadow-stream cancelled-or-closed")
    }

    @MainActor
    private func stopAndDetach(_ stream: SCStream) async -> String? {
        let (replies, sink) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let timer = Task {
            try await Task.sleep(for: .seconds(2))
            sink.yield("stop-timeout")
        }
        requestStop(stream, sink)
        var iterator = replies.makeAsyncIterator()
        let stop = await iterator.next() ?? "stop-no-reply"
        timer.cancel()
        sink.finish()
        do { try stream.removeStreamOutput(self, type: .screen) }
        catch { return "\(stop) detach-error=\((error as NSError).code)" }
        return stop == "stopped" ? nil : "\(stop) detached=true"
    }

    // Use completion handlers so both operations share the bounded waits
    // above, even if ScreenCaptureKit never completes an async request.
    private func requestStart(_ stream: SCStream, _ sink: AsyncStream<Event>.Continuation) {
        stream.startCapture { @Sendable error in
            if let error { sink.yield(.failure("start code=\((error as NSError).code)")) }
            else { sink.yield(.started) }
        }
    }

    private func requestStop(_ stream: SCStream, _ sink: AsyncStream<String>.Continuation) {
        stream.stopCapture { @Sendable error in
            if let error { sink.yield("stop-error=\((error as NSError).code)") }
            else { sink.yield("stopped") }
        }
    }
}
