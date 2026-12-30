import AppKit
import CoreImage
import ScreenCaptureKit

enum PinScreenCapture {
    @MainActor
    static func signature(for id: CGDirectDisplayID) -> PinDisplaySignature? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard CGDisplayIsOnline(id) != 0, let mode = CGDisplayCopyDisplayMode(id),
              let screen = NSScreen.screens.first(where: { $0.deviceDescription[key] as? CGDirectDisplayID == id })
        else { return nil }
        return PinDisplaySignature(id: id, frame: screen.frame, scale: screen.backingScaleFactor,
                                   pixels: CGSize(width: mode.pixelWidth, height: mode.pixelHeight),
                                   rotation: CGDisplayRotation(id), mode: mode.ioDisplayModeID)
    }

    // Filtering the whole process also excludes transient hover panels that
    // may appear after the initial window enumeration.
    static func excludingOwnWindows(_ display: SCDisplay, content: SCShareableContent,
                                    pins: Set<CGWindowID>? = nil) -> SCContentFilter? {
        let pid = ProcessInfo.processInfo.processIdentifier
        let app = content.applications.first { $0.processID == pid }
            ?? content.windows.first { $0.owningApplication?.processID == pid }?.owningApplication
        // A continuous stream must also exclude windows created in the future.
        guard app != nil || pins != nil else { return nil }
        let own = content.windows.filter { $0.owningApplication?.processID == pid }
        let choice = PinCaptureFilter.choose(hasApplication: app != nil, pinned: pins ?? [],
                                             enumerated: Set(content.windows.map(\.windowID)),
                                             owned: Set(own.map(\.windowID)))
        switch choice {
        case .process:
            guard let app else { return nil }
            return SCContentFilter(display: display, excludingApplications: [app], exceptingWindows: [])
        case .windows(let ids):
            return SCContentFilter(display: display, excludingWindows: content.windows.filter { ids.contains($0.windowID) })
        case .unavailable:
            return nil
        }
    }
}

/// Only the newest complete frame crosses the queue boundary. Never publish
/// an empty, idle or partially captured surface as a valid first image.
private final class PinStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    private let frames: AsyncStream<CGImage>.Continuation
    private let context = CIContext(options: [.cacheIntermediates: false])

    init(_ frames: AsyncStream<CGImage>.Continuation) { self.frames = frames }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { frames.finish() }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, buffer.isValid, buffer.dataReadiness == .ready,
              let items = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]], let raw = items.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw) else { return }
        if status == .stopped { frames.finish(); return }
        guard status == .complete, let pixels = buffer.imageBuffer else { return }
        let source = CIImage(cvPixelBuffer: pixels)
        guard let image = context.createCGImage(source, from: source.extent, format: .RGBA8,
                                                colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else {
            frames.finish()
            return
        }
        frames.yield(image)
    }
}

@MainActor
final class DisplayPinStream: PinVideoStream {
    private let source: PinSource
    private var task: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var owner: PinStreamOwner?

    init(source: PinSource) { self.source = source }

    private var current: PinDisplaySignature? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        return PinScreenCapture.signature(for: source.displayID)
    }

    func start(_ deliver: @escaping @MainActor (CGImage?) -> Void) {
        guard task == nil, let expected = source.signature, expected == current else { deliver(nil); return }
        let owner = PinStreamOwner(expected: expected) { status in
            if status == .stopFailed { NSLog("Finepin: live pin stream cleanup failed") }
        }
        self.owner = owner
        task = Task { [weak self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let self, !Task.isCancelled else { return }
                guard expected == current, let display = content.displays.first(where: { $0.displayID == source.displayID }),
                      display.width == Int(source.imageSize.width), display.height == Int(source.imageSize.height),
                      let filter = PinScreenCapture.excludingOwnWindows(display, content: content) else {
                    deliver(nil)
                    return
                }
                let configuration = SCStreamConfiguration()
                configuration.sourceRect = source.sourceRect
                configuration.width = Int(source.selection.width)
                configuration.height = Int(source.selection.height)
                configuration.minimumFrameInterval = CMTime(value: 1, timescale: 12)
                configuration.queueDepth = 3
                configuration.pixelFormat = kCVPixelFormatType_32BGRA
                configuration.showsCursor = false
                let pair = AsyncStream<CGImage>.makeStream(bufferingPolicy: .bufferingNewest(1))
                let output = PinStreamOutput(pair.continuation)
                let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
                try stream.addStreamOutput(output, type: .screen,
                                           sampleHandlerQueue: DispatchQueue(label: "dev.finepin.pin.frames"))
                let started = await owner.start({
                    try await stream.startCapture()
                }, stop: {
                    defer { pair.continuation.finish() }
                    do {
                        try await stream.stopCapture()
                    } catch {
                        try stream.removeStreamOutput(output, type: .screen)
                        throw error
                    }
                    try stream.removeStreamOutput(output, type: .screen)
                })
                guard !Task.isCancelled else { return }
                guard started, owner.accepts(current) else { deliver(nil); return }
                monitor = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(1)) } catch { return }
                        guard let self, !Task.isCancelled else { return }
                        guard owner.accepts(current) else { deliver(nil); return }
                    }
                }
                for await image in pair.stream {
                    guard !Task.isCancelled else { return }
                    guard owner.accepts(current) else { deliver(nil); return }
                    deliver(image)
                }
            } catch {
                if Task.isCancelled { return }
            }
            if !Task.isCancelled { deliver(nil) }
        }
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        let starting = owner?.status == .starting || owner?.status == .stopRequested
        owner?.requestStop()
        if !starting { task?.cancel() }
        task = nil
    }
}
