import AppKit
@preconcurrency import CoreMedia
@preconcurrency import ScreenCaptureKit

// Only the runner's known, still-live rear window is a permitted source.
// No display image, window list from other processes, or image file is used.
@MainActor
enum NativeShadowCapture {
    static func reference(for scene: WindowScene, fixture: RegionCaptureFixture) throws -> NativeShadowReference {
        guard #available(macOS 14.4, *),
              ProcessInfo.processInfo.environment["FINEPIN_AUTHORIZED_FIXTURE_DESKTOP"] == "1",
              fixture.guardedSavePanel, fixture.scale == 1, scene.target.scale == 1,
              fixture.displaySize == CGSize(width: 3840, height: 2160),
              let id = CGWindowID(exactly: scene.back.windowNumber), id > 0 else {
            throw RunnerError.desktopBlocked("shadow-reference expected=authorized-macOS14.4-single-3840x2160-1x")
        }
        try fixture.verifyOutputDirectory()
        try fixture.expectClosed()
        var result: Result<NativeShadowReference, Error>?
        let task = Task { @MainActor in
            do { result = .success(try await measure(scene, id: id, fixture: fixture)) }
            catch { result = .failure(error) }
        }
        defer { task.cancel() }
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        while result == nil, ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        if result == nil {
            // Keep servicing the main actor while a cancelled measurement stops
            // and detaches. A late sample cannot authorize the picker.
            task.cancel()
            let drain = ProcessInfo.processInfo.systemUptime + 4
            while result == nil, ProcessInfo.processInfo.systemUptime < drain {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
            }
            throw RunnerError.desktopBlocked("shadow-reference timeout-before-overlay drained=\(result != nil)")
        }
        guard let result else { throw RunnerError.desktopBlocked("shadow-reference missing-result") }
        let reference = try result.get()
        try fixture.expectClosed()
        try scene.checkOrder(below: 0)
        guard scene.back.windowNumber == Int(id) else { throw RunnerError.desktopBlocked("shadow-reference changed-id") }
        return reference
    }

    @available(macOS 14.4, *)
    private static func measure(_ scene: WindowScene, id: CGWindowID,
                                fixture: RegionCaptureFixture) async throws -> NativeShadowReference {
        let window = scene.back, target = scene.target, pid = getpid()
        let frontID = scene.front.windowNumber, frontFrame = scene.front.frame
        let view = window.contentView
        let expected = CGRect(x: target.frame.minX, y: fixture.displaySize.height - target.frame.maxY,
                              width: target.frame.width, height: target.frame.height)
        func check() throws {
            try Task.checkCancellation()
            try StatusItemMenuE2E.requireDesktop()
            guard fixture.process.isRunning, NSApp.isActive, NSScreen.screens.count == 1,
                  let screen = NSScreen.screens.first, window.screen === screen, screen.backingScaleFactor == 1,
                  screen.frame == CGRect(x: 0, y: 0, width: 3840, height: 2160),
                  window.windowNumber == Int(id), NSApp.window(withWindowNumber: Int(id)) === window,
                  window.hasShadow, window.level == .normal, window.isOnActiveSpace, !window.isKeyWindow,
                  window.frame == target.frame, let view, window.contentView === view, view.bounds.size == target.contentSize,
                  frontID > 0, frontID != Int(id), scene.front.windowNumber == frontID, scene.front.frame == frontFrame,
                  NSApp.window(withWindowNumber: frontID) === scene.front, NSEvent.pressedMouseButtons == 0 else {
                throw RunnerError.desktopBlocked("shadow-reference changed-owned-pair")
            }
            try scene.checkOrder(below: 0)
        }
        try check()
        try await Task.sleep(for: .milliseconds(300))
        try check()
        let current = try await SCShareableContent.currentProcess
        let matches = current.windows.filter { $0.windowID == id && $0.owningApplication?.processID == pid }
        guard matches.count == 1, let own = matches.first, own.windowLayer == NSWindow.Level.normal.rawValue,
              own.isOnScreen, own.frame == expected else {
            throw RunnerError.desktopBlocked("shadow-reference expected=unique-current-process-window actual=\(matches.count)")
        }
        let filter = SCContentFilter(desktopIndependentWindow: own)
        guard filter.contentRect == expected, filter.pointPixelScale == 1 else {
            throw RunnerError.desktopBlocked("shadow-reference invalid-filter-bounds-or-scale")
        }
        let config = SCStreamConfiguration()
        config.width = 2 * Int(expected.width)
        config.height = 2 * Int(expected.height)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.backgroundColor = .clear
        config.shouldBeOpaque = false
        config.showsCursor = false
        config.scalesToFit = false
        config.preservesAspectRatio = true
        config.ignoreShadowsSingleWindow = false
        config.ignoreGlobalClipSingleWindow = true
        config.capturesAudio = false
        print("REFERENCE_SOURCE currentProcess=true pid=\(pid) window=\(id) screenRect=\(expected) sample=\(config.width)x\(config.height) BGRA=sRGB")
        func validateSource() throws {
            try check()
            guard own.windowID == id, own.owningApplication?.processID == pid, own.frame == expected,
                  own.isOnScreen, filter.contentRect == expected, filter.pointPixelScale == 1 else {
                throw RunnerError.desktopBlocked("shadow-reference lost-source")
            }
        }
        do {
            try validateSource()
            // Keep the full native extent, including fully transparent edge
            // rows. The nonzero-alpha bounding box alone can truncate it.
            let geometry = NativeShadowGeometry(expected: expected, width: config.width, height: config.height)
            let extent = try await geometry.measure(filter: filter, config: config)
            try validateSource()
            let first = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            try validateSource()
            let reference = try NativeShadowReference(image: first, extent: extent, target: target)
            try await Task.sleep(for: .milliseconds(110))
            try validateSource()
            let second = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            try validateSource()
            try reference.requireStable(second)
            return reference
        } catch let error as RunnerError { throw error }
        catch { throw RunnerError.desktopBlocked("shadow-reference screenshot-error=\((error as NSError).code)") }
    }
}
