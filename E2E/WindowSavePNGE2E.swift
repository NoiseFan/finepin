import AppKit

@MainActor
enum WindowSavePNGE2E {
    @discardableResult
    static func run(appURL: URL) throws -> (png: Data, target: WindowCaptureTarget) {
        let name = "Window-\(UUID().uuidString).png"
        var saved: (png: Data, target: WindowCaptureTarget)?
        try RegionCaptureFixture.withCandidate(appURL: appURL, guardedSavePanel: true, afterExit: { directory in
            guard let saved else { throw RunnerError.assertionFailed("window-save missing-output") }
            try RegionSavePNGE2E.checkDirectory(directory, previous: [name: saved.png], newName: nil)
            print("STEP_PASS name=window-after-exit unchanged=1")
        }) { fixture in
            try fixture.verifyOutputDirectory()
            try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: [:], newName: nil)
            _ = try fixture.prepareGrid(round: 1)
            try WindowScene.withWindows(fixture) { scene in
                let target = scene.target
                _ = try fixture.enterRegion(round: 1)
                try fixture.clickWindow(at: scene.click, checkTarget: scene.checkOrder)
                let (panel, canvasSize) = try fixture.openWindowSavePanel()
                let png = try RegionSavePNGE2E.savePNG(fixture, panel: panel, name: name, previous: [:]) { png in
                    try WindowPNG.verify(png, canvasSize: canvasSize, target: target)
                }
                saved = (png, target)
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

    static func withWindows(_ fixture: RegionCaptureFixture, body: (WindowScene) throws -> Void) throws {
        guard let screen = NSScreen.screens.first else { throw RunnerError.desktopBlocked("window-scene no-display") }
        let content = CGRect(x: floor(screen.frame.midX) - 640, y: floor(screen.frame.midY) - 160, width: 480, height: 320)
        let cover = CGRect(x: content.maxX - 180, y: content.minY + 20, width: 210, height: 132)
        guard screen.visibleFrame.contains(content), screen.visibleFrame.contains(cover) else {
            throw RunnerError.desktopBlocked("window-scene insufficient-visible-area")
        }
        let back = SampleWindow(contentRect: content, styleMask: [.titled, .closable], backing: .buffered, defer: false)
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
            front.title = "Finepin Cover"
            front.backgroundColor = .black
            for window in [back, front] {
                window.orderFront(nil)
                window.display()
            }
            try fixture.expectClosed()
            let bounds = back.convertToScreen(view.convert(view.bounds, to: nil))
            let frontBounds = front.contentRect(forFrameRect: front.frame)
            guard bounds == content, frontBounds == cover, back.frame.height > bounds.height,
                  back.frame.width == bounds.width, back.frame.minY == bounds.minY,
                  back.hasShadow, back.styleMask.contains(.titled), back.titleVisibility == .visible,
                  windows.allSatisfy({ $0.level == .normal && $0.isVisible && $0.isOnActiveSpace
                      && $0.occlusionState.contains(.visible) && screen.visibleFrame.contains($0.frame) }) else {
                throw RunnerError.desktopBlocked("window-scene expected=two-normal-windows actual=back:\(bounds) cover:\(frontBounds)")
            }
            let rect = back.convertToScreen(stamp.convert(stamp.patch, to: nil))
            guard stamp.window === back, !stamp.isHiddenOrHasHiddenAncestor, back.frame.contains(rect),
                  rect.minY >= bounds.maxY, stamp.visibleRect.contains(stamp.patch) else {
                throw RunnerError.desktopBlocked("window-title expected=native-bar-stamp actual=\(rect)")
            }
            let titleStamp = CGRect(x: rect.minX - back.frame.minX, y: back.frame.maxY - rect.maxY,
                                    width: rect.width, height: rect.height)
            let target = WindowCaptureTarget(frame: back.frame, contentSize: bounds.size,
                                             scale: fixture.scale, titleStamp: titleStamp)
            let exposed = back.convertToScreen(view.convert(target.markers[0].rect, to: nil))
            let covered = back.convertToScreen(view.convert(target.markers[3].rect, to: nil))
            guard frontBounds.contains(covered), !front.frame.intersects(exposed) else {
                throw RunnerError.desktopBlocked("window-scene incorrect-occlusion")
            }
            let scene = WindowScene(back: back, front: front, target: target,
                                    click: CGPoint(x: exposed.midX, y: screen.frame.maxY - exposed.midY),
                                    exposed: CGPoint(x: exposed.midX, y: exposed.midY),
                                    covered: CGPoint(x: covered.midX, y: covered.midY))
            try scene.checkOrder(below: 0)
            print("STEP_PASS name=window-scene frame=\(back.frame) content=\(bounds) cover=\(frontBounds) titleStamp=\(titleStamp) click=\(scene.click)")
            try body(scene)
        } catch {
            _ = closeWindows()
            throw error
        }
        guard closeWindows() else { throw RunnerError.assertionFailed("window-cleanup still-visible") }
    }

    func checkOrder(below number: Int) throws {
        guard back.frame == target.frame, back.isVisible, front.isVisible,
              NSWindow.windowNumber(at: exposed, belowWindowWithWindowNumber: number) == back.windowNumber,
              NSWindow.windowNumber(at: covered, belowWindowWithWindowNumber: number) == front.windowNumber else {
            throw RunnerError.desktopBlocked("window-scene expected=exposed-back-and-covered-marker actual=order-changed")
        }
    }
}
