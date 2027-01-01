import AppKit
import ApplicationServices

@MainActor
enum WindowPanelOcclusionE2E {
    private static let blockedIdentifiers: Set<String> = [
        "selection.width", "selection.height", "selection.lock", "selection.fixed",
        "cancel", "output.editor", "output.save", "output.saveAs", "output.copy",
        "tool.rectangle", "tool.circle", "tool.line", "tool.arrow", "tool.pen",
        "tool.highlighter", "tool.mosaic", "tool.regionHighlight", "tool.text", "tool.number"
    ]

    static func run(appURL: URL) throws {
        guard #available(macOS 15.2, *),
              ProcessInfo.processInfo.environment["FINEPIN_AUTHORIZED_FIXTURE_DESKTOP"] == "1",
              CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess() else {
            throw RunnerError.desktopBlocked("window-panel-occlusion requires=macOS-15.2,authorized-desktop,runner-recording,post-events")
        }
        try StatusItemMenuE2E.requireDesktop()
        guard NSScreen.screens.count == 1, let screen = NSScreen.screens.first,
              screen.backingScaleFactor == 1, screen.frame == CGRect(x: 0, y: 0, width: 3840, height: 2160) else {
            throw RunnerError.desktopBlocked("window-panel-occlusion requires=single-3840x2160-1x")
        }
        let gridFrame = CGRect(x: screen.visibleFrame.minX + 20, y: screen.visibleFrame.minY + 20,
                               width: 900, height: 600)
        guard screen.visibleFrame.contains(gridFrame) else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=bounded-grid-frame")
        }
        try RegionCaptureFixture.withCandidate(appURL: appURL, syntheticGridFrame: gridFrame,
                                               guardedSavePanel: true, strictCleanup: true) { fixture in
            guard fixture.gridFrame == gridFrame else {
                throw RunnerError.assertionFailed("window-panel-occlusion grid expected=bounded actual=\(fixture.gridFrame)")
            }
            _ = try fixture.prepareGrid(round: 1)
            try WindowScene.withWindows(fixture) { scene in
                let desktop = try desktopPoint(screen: screen, grid: fixture.gridFrame, scene: scene)
                try runRoundA(fixture: fixture, scene: scene, screen: screen)
                try runRoundC(fixture: fixture, scene: scene, screen: screen, desktop: desktop)
            }
        }
    }

    private static func runRoundA(fixture: RegionCaptureFixture, scene: WindowScene,
                                  screen: NSScreen) throws {
        let panelPoint = windowPanelPoint(scene)
        let blockedQuartz = quartz(panelPoint, screen: screen)
        try BlockingPanel.withPanel(appKitPoint: panelPoint, screen: screen) { panel in
            try verifyPanel(panel, at: panelPoint, below: scene.front)
            _ = try fixture.enterRegion(round: 1)
            let originalOverlay = try requireOriginalOverlay(fixture)
            try withPointer { last in
                try move(to: blockedQuartz, known: &last)
                let overlayID = try requireOverlayAt(fixture, point: blockedQuartz)
                try verifyPanelStack(fixture, overlayID: overlayID, panel: panel,
                                     at: panelPoint, below: scene.front)
                let panelStrip = panelEdgeStrip(for: panel, screen: screen)
                let targetStrip = edgeStrip(for: scene.front, appKitY: panelPoint.y, screen: screen)
                let beforeImage = try PanelOverlayStrip.capture(panelStrip, fixture: fixture,
                                                                overlay: originalOverlay, id: overlayID,
                                                                display: screen.frame)
                try requireNoOutline(beforeImage, label: "A-before-click")
                let beforeTarget = try PanelOverlayStrip.capture(targetStrip, fixture: fixture,
                                                                 overlay: originalOverlay, id: overlayID,
                                                                 display: screen.frame)
                try requireNoOutline(beforeTarget, label: "A-before-click-target")
                _ = try requireOriginalOverlay(fixture)
                try verifyPanelStack(fixture, overlayID: overlayID, panel: panel,
                                     at: panelPoint, below: scene.front)
                try click(at: blockedQuartz, known: &last)
                try assertWaiting(fixture, expectedOverlay: originalOverlay, step: "A-panel-over-window")
                let afterImage = try PanelOverlayStrip.capture(panelStrip, fixture: fixture,
                                                               overlay: originalOverlay, id: overlayID,
                                                               display: screen.frame)
                try requireNoOutline(afterImage, label: "A-after-click")
                let afterTarget = try PanelOverlayStrip.capture(targetStrip, fixture: fixture,
                                                                overlay: originalOverlay, id: overlayID,
                                                                display: screen.frame)
                try requireNoOutline(afterTarget, label: "A-after-click-target")

                try move(to: scene.click, known: &last)
                guard try fixture.hoverOverlay(at: scene.click, above: scene.back, stable: true) != nil else {
                    throw RunnerError.assertionFailed("B-window-recovery expected=back-window-hover actual=none")
                }
                let positiveID = try requireOverlayAt(fixture, point: scene.click)
                let positiveStrip = edgeStrip(for: scene.back, appKitY: scene.exposed.y, screen: screen)
                let positiveImage = try PanelOverlayStrip.capture(positiveStrip, fixture: fixture,
                                                                  overlay: originalOverlay, id: positiveID,
                                                                  display: screen.frame)
                try requireYellowOutline(positiveImage, label: "B-window-recovery")
                try fixture.clickWindow(at: scene.click, checkTarget: scene.checkOrder)
                try waitForOutput(fixture, expectedOverlay: originalOverlay, step: "B-window-recovery")
                print("STEP_PASS name=B-window-recovery sameSession=true confirmed=1")
                try cancelOutput(fixture, step: "B-window-recovery")
                try fixture.expectClosed()
            }
        }
        print("STEP_PASS name=A-panel-over-window blocked=1 waiting=1 noOutline=1 output=0")
    }

    private static func runRoundC(fixture: RegionCaptureFixture, scene: WindowScene,
                                  screen: NSScreen, desktop: (appKit: CGPoint, quartz: CGPoint)) throws {
        guard !scene.front.frame.contains(desktop.appKit), !scene.back.frame.contains(desktop.appKit),
              !fixture.gridFrame.contains(desktop.appKit) else {
            throw RunnerError.assertionFailed("C-panel-over-desktop expected=bare-desktop-point actual=\(desktop.appKit)")
        }
        try BlockingPanel.withPanel(appKitPoint: desktop.appKit, screen: screen) { panel in
            try verifyPanel(panel, at: desktop.appKit, below: nil)
            _ = try fixture.enterRegion(round: 2)
            let originalOverlay = try requireOriginalOverlay(fixture)
            try withPointer { last in
                try move(to: desktop.quartz, known: &last)
                let overlayID = try requireOverlayAt(fixture, point: desktop.quartz)
                try verifyPanelStack(fixture, overlayID: overlayID, panel: panel,
                                     at: desktop.appKit, below: nil)
                let panelStrip = panelEdgeStrip(for: panel, screen: screen)
                let beforeImage = try PanelOverlayStrip.capture(panelStrip, fixture: fixture,
                                                                overlay: originalOverlay, id: overlayID,
                                                                display: screen.frame)
                try requireNoOutline(beforeImage, label: "C-before-click")
                let targetStrip = edgeStrip(for: scene.front,
                                            appKitY: scene.front.frame.minY + 8, screen: screen)
                let beforeTarget = try PanelOverlayStrip.capture(targetStrip, fixture: fixture,
                                                                 overlay: originalOverlay, id: overlayID,
                                                                 display: screen.frame)
                try requireNoOutline(beforeTarget, label: "C-before-click-target")
                _ = try requireOriginalOverlay(fixture)
                try verifyPanelStack(fixture, overlayID: overlayID, panel: panel,
                                     at: desktop.appKit, below: nil)
                try click(at: desktop.quartz, known: &last)
                try assertWaiting(fixture, expectedOverlay: originalOverlay, step: "C-panel-over-desktop")
                let afterImage = try PanelOverlayStrip.capture(panelStrip, fixture: fixture,
                                                               overlay: originalOverlay, id: overlayID,
                                                               display: screen.frame)
                try requireNoOutline(afterImage, label: "C-after-click")
                let afterTarget = try PanelOverlayStrip.capture(targetStrip, fixture: fixture,
                                                                overlay: originalOverlay, id: overlayID,
                                                                display: screen.frame)
                try requireNoOutline(afterTarget, label: "C-after-click-target")

                try move(to: scene.click, known: &last)
                guard try fixture.hoverOverlay(at: scene.click, above: scene.back, stable: true) != nil else {
                    throw RunnerError.assertionFailed("D-window-recovery expected=back-window-hover actual=none")
                }
                let positiveID = try requireOverlayAt(fixture, point: scene.click)
                let positiveStrip = edgeStrip(for: scene.back, appKitY: scene.exposed.y, screen: screen)
                let positiveImage = try PanelOverlayStrip.capture(positiveStrip, fixture: fixture,
                                                                  overlay: originalOverlay, id: positiveID,
                                                                  display: screen.frame)
                try requireYellowOutline(positiveImage, label: "D-window-recovery")
                try fixture.clickWindow(at: scene.click, checkTarget: scene.checkOrder)
                try waitForOutput(fixture, expectedOverlay: originalOverlay, step: "D-window-recovery")
                print("STEP_PASS name=D-window-recovery sameSession=true confirmed=1")
                try cancelOutput(fixture, step: "D-window-recovery")
                try fixture.expectClosed()
            }
        }
        print("STEP_PASS name=C-panel-over-desktop blocked=1 waiting=1 noOutline=1 output=0")
    }

    private static func desktopPoint(screen: NSScreen, grid: CGRect, scene: WindowScene)
        throws -> (appKit: CGPoint, quartz: CGPoint) {
        let visible = screen.visibleFrame
        let candidates = [CGPoint(x: scene.front.frame.maxX + 20, y: scene.front.frame.midY),
                          CGPoint(x: grid.maxX + 120, y: visible.midY),
                          CGPoint(x: visible.maxX - 120, y: visible.minY + 120)]
        guard let appKit = candidates.first(where: {
            visible.contains($0) && !grid.contains($0)
                && !scene.front.frame.contains($0) && !scene.back.frame.contains($0)
        }) else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=bare-desktop-point")
        }
        return (appKit, quartz(appKit, screen: screen))
    }

    private static func windowPanelPoint(_ scene: WindowScene) -> CGPoint {
        CGPoint(x: scene.front.frame.minX + 52, y: scene.front.frame.midY)
    }

    private static func quartz(_ appKitPoint: CGPoint, screen: NSScreen) -> CGPoint {
        CGPoint(x: appKitPoint.x, y: screen.frame.maxY - appKitPoint.y)
    }

    private static func edgeStrip(for anchor: NSWindow, appKitY: CGFloat, screen: NSScreen) -> CGRect {
        let y = floor(screen.frame.maxY - appKitY - 20)
        let x = floor(anchor.frame.maxX - 8)
        return CGRect(x: x, y: y, width: 16, height: 40)
    }

    private static func panelEdgeStrip(for panel: NSPanel, screen: NSScreen) -> CGRect {
        let y = floor(screen.frame.maxY - panel.frame.midY - 20)
        let x = floor(panel.frame.maxX - 8)
        return CGRect(x: x, y: y, width: 16, height: 40)
    }

    private static func verifyPanel(_ panel: NSPanel, at point: CGPoint, below: NSWindow?) throws {
        guard panel.isVisible, panel.windowNumber > 0, panel.level == .floating, panel.frame.contains(point),
              NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == panel.windowNumber,
              let records = CGWindowListCopyWindowInfo(.optionIncludingWindow,
                                                       CGWindowID(panel.windowNumber)) as? [[String: Any]],
              records.count == 1, let record = records.first,
              record[kCGWindowOwnerPID as String] as? pid_t == getpid(),
              (record[kCGWindowLayer as String] as? Int ?? 0) > 0 else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=floating-panel-top-layer")
        }
        if let below {
            guard NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: panel.windowNumber)
                    == below.windowNumber else {
                throw RunnerError.assertionFailed("window-panel-occlusion expected=panel-over-target")
            }
        }
        print("EVIDENCE " + "PANEL point=\(point) level=\(panel.level.rawValue) window=\(panel.windowNumber) below=\(below?.windowNumber ?? 0)")
    }

    private static func verifyPanelStack(_ fixture: RegionCaptureFixture, overlayID: CGWindowID,
                                         panel: NSPanel, at point: CGPoint, below: NSWindow?) throws {
        guard NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == Int(overlayID),
              NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: Int(overlayID)) == panel.windowNumber,
              panel.isVisible, panel.windowNumber > 0 else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=overlay-over-panel")
        }
        let lower = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: panel.windowNumber)
        if let below {
            guard lower == below.windowNumber else {
                throw RunnerError.assertionFailed("window-panel-occlusion expected=overlay-panel-target-stack actual=\(lower)")
            }
        } else {
            guard lower == 0 else {
                throw RunnerError.assertionFailed("window-panel-occlusion expected=panel-over-bare-desktop actual=\(lower)")
            }
        }
        print("EVIDENCE STACK overlay=\(overlayID) panel=\(panel.windowNumber) lower=\(lower)")
    }

    private static func requireOriginalOverlay(_ fixture: RegionCaptureFixture) throws -> AXUIElement {
        let windows = try fixture.captureWindows()
        guard windows.count == 1, let overlay = windows.first,
              let focused = try fixture.attribute(fixture.application, kAXFocusedWindowAttribute, optional: true),
              CFEqual(focused, overlay) else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=one-focused-original-overlay")
        }
        return overlay
    }

    private static func requireOverlayAt(_ fixture: RegionCaptureFixture, point: CGPoint) throws -> CGWindowID {
        guard let number = try fixture.overlayNumber(at: point), let id = CGWindowID(exactly: number) else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=overlay-hit-at-point")
        }
        return id
    }

    private static func assertWaiting(_ fixture: RegionCaptureFixture, expectedOverlay: AXUIElement,
                                     step: String) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        var stable = 0
        var last = "unobserved"
        while ProcessInfo.processInfo.systemUptime < deadline {
            let windows = try fixture.captureWindows()
            let same = windows.count == 1 && windows.first.map { CFEqual($0, expectedOverlay) } == true
            let focused = (try fixture.attribute(fixture.application, kAXFocusedWindowAttribute, optional: true))
                .map { CFEqual($0, expectedOverlay) } == true
            let ids = try windows.reduce(into: Set<String>()) { result, window in
                result.formUnion(try identifiers(window, fixture: fixture))
            }
            last = "windows=\(windows.count) same=\(same) focused=\(focused) ids=\(ids.sorted())"
            if same && focused && ids.isDisjoint(with: blockedIdentifiers) {
                stable += 1
                if stable == 2 {
                    print("EVIDENCE " + "WAITING step=\(step) sameOverlay=true focused=true stable=2 controls=0")
                    return
                }
            } else {
                stable = 0
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        throw RunnerError.assertionFailed("\(step) expected=same-focused-original-picker-two-stable-reads actual=\(last)")
    }

    private static func waitForOutput(_ fixture: RegionCaptureFixture, expectedOverlay: AXUIElement,
                                      step: String) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        var last = "unobserved"
        while ProcessInfo.processInfo.systemUptime < deadline {
            let windows = try fixture.captureWindows()
            let same = windows.count == 1 && windows.first.map { CFEqual($0, expectedOverlay) } == true
            let ids = try windows.reduce(into: Set<String>()) { result, window in
                result.formUnion(try identifiers(window, fixture: fixture))
            }
            last = "windows=\(windows.count) same=\(same) ids=\(ids.sorted())"
            if same && (ids.contains("output.saveAs") || ids.contains("output.copy")) {
                print("EVIDENCE " + "OUTPUT step=\(step) sameOverlay=true controls=1")
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        throw RunnerError.assertionFailed("\(step) expected=same-overlay-window-output-controls actual=\(last)")
    }

    private static func cancelOutput(_ fixture: RegionCaptureFixture, step: String) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while ProcessInfo.processInfo.systemUptime < deadline {
            for window in try fixture.captureWindows() {
                if let cancel = try findIdentifier("cancel", in: window, fixture: fixture) {
                    let result = AXUIElementPerformAction(cancel, kAXPressAction as CFString)
                    try fixture.checkAccess(result, operation: "\(step)-cancel")
                    guard result == .success || result == .cannotComplete else {
                        throw RunnerError.assertionFailed("\(step) expected=cancel-press actual=\(result.rawValue)")
                    }
                    print("EVIDENCE " + "CLEANUP step=\(step) cancel=pressed")
                    return
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        throw RunnerError.assertionFailed("\(step) expected=cancel-control actual=missing")
    }

    private static func identifiers(_ element: AXUIElement, fixture: RegionCaptureFixture,
                                    depth: Int = 0) throws -> Set<String> {
        guard depth < 8 else { return [] }
        var result = Set<String>()
        if let identifier = try fixture.attribute(element, kAXIdentifierAttribute, optional: true) as? String {
            result.insert(identifier)
        }
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &raw) == .success,
              let children = raw as? [AXUIElement] else { return result }
        for child in children {
            result.formUnion(try identifiers(child, fixture: fixture, depth: depth + 1))
        }
        return result
    }

    private static func findIdentifier(_ identifier: String, in element: AXUIElement,
                                       fixture: RegionCaptureFixture, depth: Int = 0) throws -> AXUIElement? {
        guard depth < 8 else { return nil }
        if try fixture.attribute(element, kAXIdentifierAttribute, optional: true) as? String == identifier {
            return element
        }
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &raw) == .success,
              let children = raw as? [AXUIElement] else { return nil }
        for child in children {
            if let match = try findIdentifier(identifier, in: child, fixture: fixture, depth: depth + 1) {
                return match
            }
        }
        return nil
    }

    private static func withPointer(_ body: (inout CGPoint) throws -> Void) throws {
        guard let original = CGEvent(source: nil)?.location else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=readable-pointer")
        }
        var bodyError: Error?
        var last = original
        do {
            try body(&last)
        } catch {
            bodyError = error
        }
        let current = CGEvent(source: nil)?.location
        let restored: Bool
        if current == original {
            restored = WindowRecoveryInput.idle(at: original)
        } else if current == last {
            restored = WindowRecoveryInput.restore(from: last, to: original)
        } else {
            restored = false
        }
        guard restored else {
            throw RunnerError.desktopBlocked("CLEANUP_FAILED window-panel-occlusion-pointer external-input-or-restore-refused")
        }
        if let bodyError { throw bodyError }
    }

    private static func move(to point: CGPoint, known: inout CGPoint) throws {
        guard WindowRecoveryInput.idle(at: known), CGEvent(source: nil)?.location == known else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=dual-source-idle-before-move")
        }
        guard let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                  mouseCursorPosition: point, mouseButton: .left) else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=move-event")
        }
        event.flags = []
        event.post(tap: .cghidEventTap)
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        guard WindowRecoveryInput.idle(at: point), CGEvent(source: nil)?.location == point else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=dual-source-idle-after-move")
        }
        known = point
    }

    private static func click(at point: CGPoint, known: inout CGPoint) throws {
        guard WindowRecoveryInput.idle(at: known), CGEvent(source: nil)?.location == known else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=known-pointer-before-click")
        }
        let before = WindowRecoveryInput.observe(.before)
        guard before.valid(original: point), WindowRecoveryInput.idle(at: point) else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=dual-source-idle-before-click")
        }
        guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                                 mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp,
                               mouseCursorPosition: point, mouseButton: .left) else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=click-events")
        }
        down.flags = []
        up.flags = []
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        let after = WindowRecoveryInput.observe(.after)
        guard after.valid(original: point, after: before.second.combined.end),
              WindowRecoveryInput.idle(at: point), NSEvent.pressedMouseButtons == 0,
              CGEvent(source: nil)?.location == point else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=dual-source-idle-after-click")
        }
        guard before.first.hid.activity.count > 5, after.second.hid.activity.count > 5 else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=mouse-event-counters")
        }
        let hidDown = after.second.hid.activity[4] &- before.first.hid.activity[4]
        let hidUp = after.second.hid.activity[5] &- before.first.hid.activity[5]
        let combinedDown = after.second.combined.activity[4] &- before.first.combined.activity[4]
        let combinedUp = after.second.combined.activity[5] &- before.first.combined.activity[5]
        guard hidDown == 1, hidUp == 1, combinedDown == 1, combinedUp == 1 else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=one-down-one-up actual=hid:\(hidDown),\(hidUp) combined:\(combinedDown),\(combinedUp)")
        }
        known = point
        print("EVIDENCE INPUT point=\(point) delivered=true hidDown=1 hidUp=1 combinedDown=1 combinedUp=1 buttons=0")
    }

    private static func requireNoOutline(_ image: CGImage, label: String) throws {
        guard let report = PanelOcclusionPixelEvidence.inspect(image), report.opaquePixels > 0,
              report.yellowPixels == 0, report.greenPixels == 0 else {
            throw RunnerError.assertionFailed("\(label) expected=no-visible-outline actual=\(String(describing: PanelOcclusionPixelEvidence.inspect(image)))")
        }
        print("PIXEL_PASS name=\(label) yellow=0 green=0 opaque=\(report.opaquePixels)")
        print("EVIDENCE " + "PIXEL step=\(label) yellow=0 green=0 opaque=\(report.opaquePixels)")
    }

    private static func requireYellowOutline(_ image: CGImage, label: String) throws {
        guard let report = PanelOcclusionPixelEvidence.inspect(image), report.yellowPixels >= 4 else {
            throw RunnerError.assertionFailed("\(label) expected=yellow-hover-outline actual=\(String(describing: PanelOcclusionPixelEvidence.inspect(image)))")
        }
        print("PIXEL_PASS name=\(label) yellow=\(report.yellowPixels)")
        print("EVIDENCE " + "PIXEL step=\(label) yellow=\(report.yellowPixels) green=\(report.greenPixels)")
    }

}

@MainActor
private final class BlockingPanel: NSPanel {
    static func withPanel(appKitPoint: CGPoint, screen: NSScreen,
                          _ body: (NSPanel) throws -> Void) throws {
        let size = CGSize(width: 120, height: 96)
        let frame = CGRect(x: appKitPoint.x - size.width / 2, y: appKitPoint.y - size.height / 2,
                           width: size.width, height: size.height)
        guard screen.visibleFrame.contains(frame) else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=visible-floating-panel")
        }
        let panel = Self(frame: frame)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.isOpaque = true
        panel.backgroundColor = NSColor(calibratedWhite: 0.18, alpha: 1)
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        panel.contentView = NSView(frame: .zero)
        panel.orderFrontRegardless()
        panel.display()
        var bodyError: Error?
        do {
            guard panel.isVisible, panel.windowNumber > 0, panel.level == .floating else {
                throw RunnerError.desktopBlocked("window-panel-occlusion expected=visible-floating-panel")
            }
            try body(panel)
        } catch {
            bodyError = error
        }
        panel.orderOut(nil)
        panel.close()
        guard !panel.isVisible else {
            throw RunnerError.desktopBlocked("CLEANUP_FAILED floating-panel still-visible")
        }
        if let bodyError { throw bodyError }
    }

    private init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
    }

    required init?(coder: NSCoder) { nil }
}
