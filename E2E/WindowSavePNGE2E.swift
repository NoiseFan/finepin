import AppKit

@MainActor
enum WindowSavePNGE2E {
    @discardableResult
    static func run(appURL: URL, compareNativeShadow: Bool = false,
                    editorLayout: RecoveryLayout? = nil) throws -> (png: Data, target: WindowCaptureTarget) {
        let name = "Window-\(UUID().uuidString).png"
        var saved: (png: Data, target: WindowCaptureTarget)?
        try RegionCaptureFixture.withCandidate(appURL: appURL, guardedSavePanel: true,
                                               strictCleanup: editorLayout != nil, afterExit: { directory in
            guard let saved else { throw RunnerError.assertionFailed("window-save missing-output") }
            try RegionSavePNGE2E.checkDirectory(directory, previous: [name: saved.png], newName: nil)
            print("STEP_PASS name=window-after-exit unchanged=1")
        }) { fixture in
            try fixture.verifyOutputDirectory()
            try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: [:], newName: nil)
            _ = try fixture.prepareGrid(round: 1)
            try WindowScene.withWindows(fixture, buttonlessTarget: compareNativeShadow, editorLayout: editorLayout) { scene in
                let target = scene.target
                let reference = compareNativeShadow ? try NativeShadowCapture.reference(for: scene, fixture: fixture) : nil
                _ = try fixture.enterRegion(round: 1)
                try fixture.clickWindow(at: scene.click, verifyPointer: editorLayout != nil, checkTarget: scene.checkOrder)
                let (panel, canvasSize) = try fixture.openWindowSavePanel(throughEditor: editorLayout != nil)
                let png = try RegionSavePNGE2E.savePNG(fixture, panel: panel, name: name, previous: [:]) { png in
                    try WindowPNG.verify(png, canvasSize: canvasSize, target: target,
                                         requireContentEdges: editorLayout != nil)
                }
                saved = (png, target)
                try reference?.verify(png)
                print("STEP_PASS name=window-save file=\(name) bytes=\(png.count)")
            }
        }
        guard let saved else { throw RunnerError.assertionFailed("window-save missing-output") }
        return saved
    }
}

private final class WindowMarkers: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        WindowCaptureTarget.background.color.setFill()
        bounds.fill()
        for marker in WindowCaptureTarget.markers {
            marker.color.color.setFill()
            marker.rect.fill()
        }
    }
}

// The target keeps its native title bar. An accessory in that bar provides
// a deterministic pixel reference independent of the user's appearance.
private final class WindowTitleStamp: NSView {
    var patch: CGRect { CGRect(x: floor(bounds.midX) - 8, y: floor(bounds.midY) - 4, width: 16, height: 8) }

    override func draw(_ dirtyRect: NSRect) {
        WindowCaptureTarget.stampColor.color.setFill()
        patch.fill()
    }
}

// Keep the original full-screen fixture key and leave its center exposed.
private final class SampleWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
struct WindowScene {
    let back: NSWindow
    let front: NSWindow
    let target: WindowCaptureTarget
    let click: CGPoint
    let exposed: CGPoint
    let covered: CGPoint

    static func withWindows(_ fixture: RegionCaptureFixture, buttonlessTarget: Bool = false,
                            editorLayout: RecoveryLayout? = nil, body: (WindowScene) throws -> Void) throws {
        guard let screen = NSScreen.screens.first else { throw RunnerError.desktopBlocked("window-scene no-display") }
        if let editorLayout {
            guard !buttonlessTarget, screen.frame == editorLayout.display, screen.visibleFrame == editorLayout.visible,
                  fixture.scale == 1 else { throw RunnerError.desktopBlocked("window-editor display-changed") }
        }
        let content = editorLayout?.editorContent
            ?? CGRect(x: floor(screen.frame.midX) - 640, y: floor(screen.frame.midY) - 160, width: 480, height: 320)
        let cover = CGRect(x: content.maxX - 180, y: content.minY + 20, width: 210, height: 132)
        guard screen.visibleFrame.contains(content), screen.visibleFrame.contains(cover) else {
            throw RunnerError.desktopBlocked("window-scene insufficient-visible-area")
        }
        // The native traffic lights change appearance as the picker takes focus.
        // Keep a titled target for the shadow comparison and compare every pixel.
        let style: NSWindow.StyleMask = buttonlessTarget ? [.titled] : [.titled, .closable]
        let back = SampleWindow(contentRect: content, styleMask: style, backing: .buffered, defer: false)
        let front = SampleWindow(contentRect: cover, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let windows = [front, back]
        func closeWindows() -> Bool {
            for window in windows { window.close() }
            let closed = windows.allSatisfy { !$0.isVisible }
            if closed { print("CLEANUP_PASS window-target-and-cover") }
            else { fputs("CLEANUP_FAILED window-target-and-cover\n", stderr) }
            return closed
        }
        do {
            for window in windows {
                window.isReleasedWhenClosed = false
                window.hasShadow = true
                window.animationBehavior = .none
            }
            let view = WindowMarkers(frame: CGRect(origin: .zero, size: content.size))
            back.contentView = view
            back.title = "Finepin Window Target"
            let accessory = NSTitlebarAccessoryViewController()
            let stamp = WindowTitleStamp(frame: CGRect(x: 0, y: 0, width: 48, height: 14))
            accessory.view = stamp
            accessory.layoutAttribute = .right
            back.addTitlebarAccessoryViewController(accessory)
            let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            if buttonlessTarget {
                for button in buttons { back.standardWindowButton(button)?.isHidden = true }
            }
            front.title = "Finepin Cover"
            front.backgroundColor = .black
            for window in [back, front] {
                window.orderFront(nil)
                window.display()
            }
            let backID = back.windowNumber, frontID = front.windowNumber
            guard backID > 0, frontID > 0, backID != frontID else {
                throw RunnerError.desktopBlocked("window-scene expected=distinct-window-ids")
            }
            // Only wait for the original windows to settle. Never re-order,
            // redraw or send input in response to an unready observation.
            try fixture.expectClosed()
            let start = ProcessInfo.processInfo.systemUptime
            var previous: (target: WindowCaptureTarget, cover: CGRect)?
            var ready: WindowScene?
            var last = "not-observed"
            for attempt in 1...30 {
                if attempt > 1 { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05)) }
                try StatusItemMenuE2E.requireDesktop()
                guard fixture.process.isRunning, NSScreen.screens == [screen], back.windowNumber == backID,
                      front.windowNumber == frontID, NSApp.window(withWindowNumber: backID) === back,
                      NSApp.window(withWindowNumber: frontID) === front, back.contentView === view else {
                    throw RunnerError.desktopBlocked("window-scene original-pair-or-session-changed")
                }
                let bounds = back.convertToScreen(view.convert(view.bounds, to: nil))
                let frontBounds = front.contentRect(forFrameRect: front.frame)
                let rect = back.convertToScreen(stamp.convert(stamp.patch, to: nil))
                let titleStamp = CGRect(x: rect.minX - back.frame.minX, y: back.frame.maxY - rect.maxY,
                                        width: rect.width, height: rect.height)
                let target = WindowCaptureTarget(frame: back.frame, contentSize: bounds.size,
                                                 scale: fixture.scale, titleStamp: titleStamp)
                let exposed = back.convertToScreen(view.convert(target.markers[0].rect, to: nil))
                let covered = back.convertToScreen(view.convert(target.markers[3].rect, to: nil))
                let scene = WindowScene(back: back, front: front, target: target,
                                        click: CGPoint(x: exposed.midX, y: screen.frame.maxY - exposed.midY),
                                        exposed: CGPoint(x: exposed.midX, y: exposed.midY),
                                        covered: CGPoint(x: covered.midX, y: covered.midY))
                let normal = windows.allSatisfy { $0.level == .normal && $0.isVisible && $0.isOnActiveSpace
                    && $0.occlusionState.contains(.visible) && screen.visibleFrame.contains($0.frame) }
                let layout = bounds == content && frontBounds == cover && back.frame.height > bounds.height
                    && back.frame.width == bounds.width && back.frame.minY == bounds.minY
                    && back.hasShadow && back.styleMask.contains(.titled) && back.titleVisibility == .visible
                let titleOK = stamp.window === back && !stamp.isHiddenOrHasHiddenAncestor && back.frame.contains(rect)
                    && rect.minY >= bounds.maxY && stamp.visibleRect.contains(stamp.patch)
                let overlap = frontBounds.contains(covered) && !front.frame.intersects(exposed)
                let backHit = NSWindow.windowNumber(at: scene.exposed, belowWindowWithWindowNumber: 0) == backID
                let frontHit = NSWindow.windowNumber(at: scene.covered, belowWindowWithWindowNumber: 0) == frontID
                let buttonsOK = !buttonlessTarget || buttons.allSatisfy {
                    back.standardWindowButton($0)?.isHiddenOrHasHiddenAncestor != false
                }
                let valid = normal && layout && titleOK && overlap && backHit && frontHit && buttonsOK
                let stable = valid && previous?.target.frame == target.frame && previous?.cover == front.frame
                    && previous?.target.titleStamp == titleStamp && previous?.target.scale == target.scale
                let detail = "normal=\(normal) layout=\(layout) stamp=\(titleOK) overlap=\(overlap) hits=\(backHit),\(frontHit)"
                    + " visible=\(back.isVisible),\(front.isVisible) activeSpace=\(back.isOnActiveSpace),\(front.isOnActiveSpace)"
                    + " unoccluded=\(back.occlusionState.contains(.visible)),\(front.occlusionState.contains(.visible))"
                    + " back=\(bounds) cover=\(frontBounds) titleStamp=\(titleStamp)"
                    + (buttonlessTarget ? " buttonlessTarget=true buttonsHidden=\(buttonsOK)" : "")
                let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                if last != detail || stable || attempt == 30 {
                    print("WINDOW_SCENE frame=\(attempt) elapsedMs=\(ms) stable=\(stable) \(detail)")
                }
                last = detail
                if stable {
                    try scene.checkOrder(below: 0)
                    ready = scene
                    break
                }
                previous = valid ? (target, front.frame) : nil
            }
            guard let scene = ready else {
                throw RunnerError.desktopBlocked("window-scene expected=two-stable-normal-windows actual=\(last)")
            }
            print("STEP_PASS name=window-scene frame=\(scene.target.frame) content=\(content) cover=\(cover) titleStamp=\(scene.target.titleStamp) click=\(scene.click) stableFrames=2")
            try body(scene)
        } catch {
            if !closeWindows(), editorLayout != nil {
                throw RunnerError.desktopBlocked("CLEANUP_FAILED editor-windows original=\(error)")
            }
            throw error
        }
        guard closeWindows() else {
            if editorLayout != nil { throw RunnerError.desktopBlocked("CLEANUP_FAILED editor-windows") }
            throw RunnerError.assertionFailed("window-cleanup still-visible")
        }
    }

    func checkOrder(below number: Int) throws {
        guard back.frame == target.frame, back.isVisible, front.isVisible,
              NSWindow.windowNumber(at: exposed, belowWindowWithWindowNumber: number) == back.windowNumber,
              NSWindow.windowNumber(at: covered, belowWindowWithWindowNumber: number) == front.windowNumber else {
            throw RunnerError.desktopBlocked("window-scene expected=exposed-back-and-covered-marker actual=order-changed")
        }
    }
}
