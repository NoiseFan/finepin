import AppKit
import ApplicationServices
import ScreenCaptureKit

// The caller supplies its original focused Finepin overlay and a live test
// window below it. The rectangle uses Quartz points (top left, y down).
@MainActor
enum WindowOverlayStrip {
    static func capture(_ strip: CGRect, fixture: RegionCaptureFixture, overlay: AXUIElement,
                        id: CGWindowID, above anchor: NSWindow,
                        display frame: CGRect = CGRect(x: 0, y: 0, width: 3840, height: 2160)) throws -> CGImage {
        guard #available(macOS 15.2, *) else { throw blocked("filter-verification-unavailable") }
        guard strip.size.width > 0, strip.size.height > 0, strip.width <= 512, strip.height <= 40,
              strip == strip.integral, frame.contains(strip), id != kCGNullWindowID,
              let anchorID = CGWindowID(exactly: anchor.windowNumber), anchorID != kCGNullWindowID,
              anchorID != id, let screen = anchor.screen,
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            throw blocked("invalid-strip-or-anchor")
        }
        let anchorFrame = anchor.frame
        let quartz = CGRect(x: anchorFrame.minX, y: frame.maxY - anchorFrame.maxY,
                            width: anchorFrame.width, height: anchorFrame.height)
        let pid = fixture.process.processIdentifier
        let binding = Binding(fixture: fixture, panel: overlay, id: id, pid: pid, anchor: anchor, anchorID: anchorID,
                              anchorFrame: quartz, displayID: displayID, display: frame, strip: strip)
        try binding.verify()
        // The CLI pumps the main run loop. Keep the result local to this call.
        // A timeout cancels further work even if a framework reply arrives late.
        var reply: Result<CGImage, Error>?
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        let request = Task { @MainActor in
            do {
                let image = try await binding.read()
                try Task.checkCancellation()
                reply = .success(image)
            } catch {
                guard !Task.isCancelled else { return }
                if let failure = error as? RunnerError { reply = .failure(failure) }
                else { reply = .failure(blocked("screen-capture-kit-code-\((error as NSError).code)")) }
            }
        }
        defer { request.cancel() }
        while reply == nil && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        guard let reply, ProcessInfo.processInfo.systemUptime <= deadline else { throw blocked("timeout") }
        let image = try reply.get()
        try binding.verify()
        guard image.width == Int(strip.width), image.height == Int(strip.height) else {
            throw blocked("unexpected-image-size-\(image.width)x\(image.height)")
        }
        return image
    }

    private static func blocked(_ reason: String) -> RunnerError {
        .desktopBlocked("window-overlay-strip \(reason)")
    }

    @MainActor
    private struct Binding {
        let fixture: RegionCaptureFixture
        let panel: AXUIElement
        let id: CGWindowID
        let pid: pid_t
        let anchor: NSWindow
        let anchorID: CGWindowID
        let anchorFrame: CGRect
        let displayID: CGDirectDisplayID
        let display: CGRect
        let strip: CGRect

        func verify() throws {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.environment["FINEPIN_AUTHORIZED_FIXTURE_DESKTOP"] == "1",
                  fixture.process.isRunning, pid > 0, pid == fixture.process.processIdentifier,
                  CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess() else {
                throw blocked("missing-candidate-or-permissions")
            }
            try StatusItemMenuE2E.requireDesktop()
            guard NSScreen.screens.count == 1, let screen = NSScreen.screens.first, anchor.screen == screen,
                  screen.frame == display, screen.backingScaleFactor == 1, fixture.scale == 1,
                  screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID == displayID,
                  CGDisplayBounds(displayID) == display, anchor.isVisible, anchor.isOnActiveSpace,
                  anchor.windowNumber == Int(anchorID), NSApp.window(withWindowNumber: Int(anchorID)) === anchor,
                  anchor.level == .normal, anchorFrame.intersects(strip),
                  anchor.frame == CGRect(x: anchorFrame.minX, y: display.maxY - anchorFrame.maxY,
                                         width: anchorFrame.width, height: anchorFrame.height) else {
                throw blocked("fixture-or-display-changed")
            }
            var owner: pid_t = 0
            let windows = try fixture.captureWindows()
            guard windows.count == 1, CFEqual(windows[0], panel),
                  AXUIElementGetPid(panel, &owner) == .success, owner == pid,
                  let focus = try fixture.attribute(fixture.application, kAXFocusedWindowAttribute), CFEqual(focus, panel),
                  try StatusMenu(process: fixture.process).onScreen(panel) == display else {
                throw blocked("overlay-focus-changed")
            }
            // Check topmost identity and our own backing windows without a
            // desktop window list. No properties of foreign windows are read.
            for x in [strip.minX + 0.5, strip.midX, strip.maxX - 0.5] {
                for y in [strip.minY + 0.5, strip.maxY - 0.5] {
                    let location = CGPoint(x: x, y: display.maxY - y)
                    let below = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: Int(id))
                    guard NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0) == Int(id),
                          below > 0, let own = NSApp.window(withWindowNumber: below),
                          own.isVisible, own.isOnActiveSpace, own.frame.contains(location) else {
                        throw blocked("strip-outside-test-windows")
                    }
                }
            }
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(strip.midX),
                                                   Float(strip.midY), &hit) == .success,
                  let hit, AXUIElementGetPid(hit, &owner) == .success, owner == pid,
                  let records = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
                  records.count == 1, let entry = records.first,
                  entry[kCGWindowNumber as String] as? CGWindowID == id,
                  entry[kCGWindowOwnerPID as String] as? pid_t == pid,
                  entry[kCGWindowLayer as String] as? Int == NSWindow.Level.screenSaver.rawValue,
                  entry[kCGWindowIsOnscreen as String] as? Bool == true,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  CGRect(dictionaryRepresentation: bounds) == display else {
                throw blocked("overlay-id-pid-layer-or-frame")
            }
        }

        @available(macOS 15.2, *)
        func read() async throws -> CGImage {
            try Task.checkCancellation()
            let local = try await SCShareableContent.currentProcess
            try verify()
            let matches = local.windows.filter { $0.windowID == anchorID }
            guard matches.count == 1, let own = matches.first, own.owningApplication?.processID == getpid(),
                  own.isOnScreen, own.windowLayer == 0, own.frame == anchorFrame else {
                throw blocked("unverified-anchor")
            }
            let above = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnlyAbove: own)
            try verify()
            // Inspect only the ID until we have exactly one match, then PID
            // before any geometry. Do not read titles or enumerate owners.
            let overlays = above.windows.filter { $0.windowID == id }
            guard overlays.count == 1, let target = overlays.first, target.owningApplication?.processID == pid,
                  target.isOnScreen, target.windowLayer == NSWindow.Level.screenSaver.rawValue, target.frame == display,
                  above.displays.count == 1, let device = above.displays.first,
                  device.displayID == displayID, device.frame == display else { throw blocked("unverified-overlay") }

            let filter = SCContentFilter(display: device, including: [target])
            filter.includeMenuBar = false
            let selected = filter.includedWindows
            guard selected.count == 1, let only = selected.first, only.windowID == id,
                  only.owningApplication?.processID == pid, !filter.includeMenuBar,
                  filter.pointPixelScale == 1, filter.contentRect == display else {
                throw blocked("filter-mismatch")
            }
            let config = SCStreamConfiguration()
            config.sourceRect = strip
            config.width = Int(strip.width)
            config.height = Int(strip.height)
            config.destinationRect = CGRect(origin: .zero, size: strip.size)
            config.scalesToFit = false
            config.captureResolution = .nominal
            config.showsCursor = false
            config.showMouseClicks = false
            config.ignoreShadowsDisplay = true
            config.ignoreShadowsSingleWindow = true
            config.includeChildWindows = false
            config.capturesAudio = false
            config.captureMicrophone = false
            guard config.sourceRect == strip, config.width == Int(strip.width), config.height == Int(strip.height),
                  config.destinationRect == CGRect(origin: .zero, size: strip.size),
                  !config.showsCursor, !config.showMouseClicks, !config.includeChildWindows,
                  config.ignoreShadowsDisplay, config.ignoreShadowsSingleWindow else { throw blocked("configuration") }
            try verify()
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
    }
}
