import CoreGraphics
import Foundation

@MainActor
protocol PinVideoStream: AnyObject {
    func start(_ deliver: @escaping @MainActor (CGImage?) -> Void)
    func stop()
}

/// Each attempt owns exactly one stream. Closing the gate before stopping
/// the producer makes late callbacks harmless, even during startup.
@MainActor
final class LivePinSession {
    private let source: PinSource
    private let markup: ShapeMarkup
    private let scale: CGFloat
    private var stream: PinVideoStream?
    private var timeout: Task<Void, Never>?
    private(set) var receivedFrame = false
    var onFrame: ((LivePinSession, PinFrame) -> Void)?
    var onFailure: ((LivePinSession) -> Void)?

    init(source: PinSource, markup: ShapeMarkup, scale: CGFloat, stream: PinVideoStream) {
        self.source = source
        self.markup = markup
        self.scale = scale
        self.stream = stream
    }

    func start(deadline: Duration = .seconds(5)) {
        guard let stream, timeout == nil, !receivedFrame else { return }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: deadline) } catch { return }
            if self?.receivedFrame == false { self?.fail() }
        }
        stream.start { [weak self] image in
            guard let self, self.stream != nil else { return }
            guard let image else { fail(); return }
            guard let frame = PinFrame(sample: image, source: source, markup: markup, scale: scale) else {
                if receivedFrame { fail() }
                return
            }
            receivedFrame = true
            timeout?.cancel()
            timeout = nil
            onFrame?(self, frame)
        }
    }

    private func fail() {
        let action = onFailure
        stop()
        action?(self)
    }

    func stop() {
        let active = stream
        stream = nil
        timeout?.cancel()
        timeout = nil
        onFrame = nil
        onFailure = nil
        active?.stop()
    }
}
