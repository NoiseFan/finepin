import AppKit
import ApplicationServices
import ScreenCaptureKit

@MainActor
enum PanelOverlayStrip {
    static func capture(_ strip: CGRect, fixture: RegionCaptureFixture, overlay: AXUIElement,
                        id: CGWindowID, display: CGRect) throws -> CGImage {
        guard #available(macOS 15.2, *), strip == strip.integral, strip.width > 0,
              strip.height > 0, strip.width <= 512, strip.height <= 40,
              display.contains(strip), id != kCGNullWindowID else {
            throw RunnerError.desktopBlocked("panel-overlay-strip invalid-strip")
        }
        let windows = try fixture.captureWindows()
        guard windows.count == 1, CFEqual(windows[0], overlay),
              let focused = try fixture.attribute(fixture.application, kAXFocusedWindowAttribute, optional: true),
              CFEqual(focused, overlay), fixture.process.isRunning,
              let screen = NSScreen.screens.first, screen.frame == display,
              screen.backingScaleFactor == 1, CGPreflightScreenCaptureAccess() else {
            throw RunnerError.desktopBlocked("panel-overlay-strip expected=original-focused-overlay")
        }
        var reply: Result<CGImage, Error>?
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        let task = Task { @MainActor in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                try Task.checkCancellation()
                let matches = content.windows.filter { $0.windowID == id }
                guard matches.count == 1, let target = matches.first,
                      target.owningApplication?.processID == fixture.process.processIdentifier,
                      target.isOnScreen, target.windowLayer == NSWindow.Level.screenSaver.rawValue,
                      target.frame == display,
                      let device = content.displays.first(where: { $0.frame == display }) else {
                    throw RunnerError.desktopBlocked("panel-overlay-strip expected=one-screen-saver-overlay")
                }
                let filter = SCContentFilter(display: device, including: [target])
                filter.includeMenuBar = false
                let configuration = SCStreamConfiguration()
                configuration.sourceRect = strip
                configuration.width = Int(strip.width)
                configuration.height = Int(strip.height)
                configuration.destinationRect = CGRect(origin: .zero, size: strip.size)
                configuration.scalesToFit = false
                configuration.captureResolution = .nominal
                configuration.showsCursor = false
                configuration.showMouseClicks = false
                configuration.ignoreShadowsDisplay = true
                configuration.ignoreShadowsSingleWindow = true
                configuration.includeChildWindows = false
                configuration.capturesAudio = false
                configuration.captureMicrophone = false
                reply = .success(try await SCScreenshotManager.captureImage(contentFilter: filter,
                                                                             configuration: configuration))
            } catch {
                if !Task.isCancelled { reply = .failure(error) }
            }
        }
        defer { task.cancel() }
        while reply == nil && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        guard let reply, ProcessInfo.processInfo.systemUptime <= deadline else {
            throw RunnerError.desktopBlocked("panel-overlay-strip timeout")
        }
        let image = try reply.get()
        guard image.width == Int(strip.width), image.height == Int(strip.height) else {
            throw RunnerError.desktopBlocked("panel-overlay-strip unexpected-size=\(image.width)x\(image.height)")
        }
        return image
    }
}
