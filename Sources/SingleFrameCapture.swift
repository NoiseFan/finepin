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

        return try await streamSample(contentFilter: contentFilter, configuration: configuration, window: false).image
    }

    static func streamSample(contentFilter: SCContentFilter,
                             configuration: SCStreamConfiguration, window: Bool = true) async throws -> SingleFrameOutput.Sample {
        let output = SingleFrameOutput(width: configuration.width, height: configuration.height, window: window)
        let stream = SCStream(filter: contentFilter, configuration: configuration, delegate: output)
        try stream.addStreamOutput(output, type: .screen,
                                   sampleHandlerQueue: DispatchQueue(label: "dev.finepin.snapshot"))
        defer { try? stream.removeStreamOutput(output, type: .screen) }
        return try await output.captureSample(start: { try await stream.startCapture() },
                                              stop: { try await stream.stopCapture() })
    }

    // macOS 13 lacks SCStreamConfiguration's single-window framing switch.
    // Quartz supplies the selected ID's native extent, including its shadow.
    @available(macOS, introduced: 13, obsoleted: 14)
    static func legacyWindow(_ id: CGWindowID, framed: Bool) throws -> CGImage {
        let options: CGWindowImageOption = framed ? .bestResolution : [.bestResolution, .boundsIgnoreFraming]
        guard id != 0, let image = CGWindowListCreateImage(.null, .optionIncludingWindow, id, options) else {
            throw FinepinWindowCapturePlan.Error.invalidRenderedBounds
        }
        return image
    }
}
