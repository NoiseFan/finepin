import ScreenCaptureKit

@MainActor
enum SingleFrameCapture {
    static func captureImage(contentFilter: SCContentFilter,
                             configuration: SCStreamConfiguration) async throws -> CGImage {
        try Task.checkCancellation()
        if #available(macOS 14, *) {
            return try await SCScreenshotManager.captureImage(contentFilter: contentFilter,
                                                              configuration: configuration)
        }

        let output = SingleFrameOutput(width: configuration.width, height: configuration.height)
        let stream = SCStream(filter: contentFilter, configuration: configuration, delegate: output)
        try stream.addStreamOutput(output, type: .screen,
                                   sampleHandlerQueue: DispatchQueue(label: "dev.finepin.snapshot"))
        defer { try? stream.removeStreamOutput(output, type: .screen) }
        return try await output.capture(start: { try await stream.startCapture() },
                                        stop: { try await stream.stopCapture() })
    }
}
