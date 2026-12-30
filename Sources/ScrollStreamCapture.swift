import CoreImage
import ScreenCaptureKit

extension ScrollStream {
    convenience init(source: PinSource) {
        self.init(source: source, current: {
            guard CGPreflightScreenCaptureAccess() else { return nil }
            return PinScreenCapture.signature(for: source.displayID)
        }, connect: { source, feed in
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            try Task.checkCancellation()
            guard let display = content.displays.first(where: { $0.displayID == source.displayID }),
                  CGSize(width: display.width, height: display.height) == source.imageSize,
                  let filter = PinScreenCapture.excludingOwnWindows(display, content: content) else {
                throw ScrollStreamCapture.Error.unavailable
            }
            return ScrollStreamCapture(source: source, filter: filter, feed: feed)
        })
    }
}

@MainActor
private final class ScrollStreamCapture: ScrollStreamDriver {
    enum Error: Swift.Error { case unavailable }

    private let stream: SCStream
    private let output: ScrollStreamOutput

    init(source: PinSource, filter: SCContentFilter, feed: ScrollStreamFeed) {
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = source.sourceRect
        configuration.width = Int(source.selection.width)
        configuration.height = Int(source.selection.height)
        configuration.queueDepth = 3
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = false
        output = ScrollStreamOutput(feed: feed)
        stream = SCStream(filter: filter, configuration: configuration, delegate: output)
    }

    func start() async throws {
        try stream.addStreamOutput(output, type: .screen,
                                   sampleHandlerQueue: DispatchQueue(label: "dev.finepin.scroll.frames"))
        do {
            try await stream.startCapture()
        } catch {
            try? stream.removeStreamOutput(output, type: .screen)
            throw error
        }
    }

    func stop() async throws {
        do {
            try await stream.stopCapture()
        } catch {
            try? stream.removeStreamOutput(output, type: .screen)
            throw error
        }
        try stream.removeStreamOutput(output, type: .screen)
    }
}

private final class ScrollStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    private let feed: ScrollStreamFeed
    private let context = CIContext(options: [.cacheIntermediates: false])

    init(feed: ScrollStreamFeed) { self.feed = feed }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { feed.finish() }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !feed.finished else { return }
        guard buffer.isValid,
              let items = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]], let item = items.first,
              let raw = item[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else {
            feed.finish()
            return
        }
        switch status {
        case .complete:
            guard buffer.dataReadiness == .ready, let pixels = buffer.imageBuffer,
                  let time = item[.displayTime] as? UInt64, time > 0,
                  let space = CGColorSpace(name: CGColorSpace.sRGB) else { feed.finish(); return }
            let source = CIImage(cvPixelBuffer: pixels)
            guard let image = context.createCGImage(source, from: source.extent, format: .RGBA8,
                                                    colorSpace: space) else { feed.finish(); return }
            feed.complete(image, at: time)
        case .idle:
            // Idle samples need no pixel buffer. A missing timestamp cannot
            // establish freshness, even if the callback just arrived.
            if let time = item[.displayTime] as? UInt64 { feed.idle(at: time) }
        case .started:
            break
        case .blank, .suspended, .stopped:
            feed.finish()
        @unknown default:
            feed.finish()
        }
    }
}
