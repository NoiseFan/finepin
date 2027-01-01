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
                let panelCenter = panelCenter(scene)
                let desktop = try desktopPoint(screen: screen, grid: fixture.gridFrame, scene: scene,
                                              panelCenter: panelCenter)
                try provePanelGeometry(center: panelCenter, scene: scene, desktop: desktop.appKit)
                try runRoundA(fixture: fixture, scene: scene, screen: screen, panelCenter: panelCenter)
                try runRoundC(fixture: fixture, scene: scene, screen: screen, desktop: desktop,
                              panelCenter: panelCenter)
            }
        }
    }

    private static func runRoundA(fixture: RegionCaptureFixture, scene: WindowScene,
                                  screen: NSScreen, panelCenter: CGPoint) throws {
        let panelPoint = CGPoint(x: scene.front.frame.maxX - 15, y: scene.front.frame.midY)
        let blockedQuartz = quartz(panelPoint, screen: screen)
        try BlockingPanel.withPanel(center: panelCenter, screen: screen, point: panelPoint, below: scene.front) { panel in
            _ = try fixture.enterRegion(round: 1)
            let originalOverlay = try requireOriginalOverlay(fixture)
            try withPointer { last in
                try move(to: blockedQuartz, known: &last)
                let overlayID = try requireOverlayAt(fixture, point: blockedQuartz)
                try verifyPanelStack(fixture, overlayID: overlayID, panel: panel,
                                     at: panelPoint, below: scene.front, screen: screen)
                let panelStrip = panelEdgeStrip(for: panel, screen: screen)
                let targetStrip = edgeStrip(for: scene.front, appKitY: panelPoint.y, screen: screen)
                let backStrip = edgeStrip(for: scene.back, appKitY: scene.exposed.y, screen: screen)
                let beforeImage = try PanelOverlayStrip.capture(panelStrip, fixture: fixture,
                                                                overlay: originalOverlay, id: overlayID,
                                                                display: screen.frame)
                try requireNoOutline(beforeImage, label: "A-before-click")
                let beforeTarget = try PanelOverlayStrip.capture(targetStrip, fixture: fixture,
                                                                 overlay: originalOverlay, id: overlayID,
                                                                 display: screen.frame)
                try requireNoOutline(beforeTarget, label: "A-before-click-target")
                let beforeBack = try PanelOverlayStrip.capture(backStrip, fixture: fixture,
                                                               overlay: originalOverlay, id: overlayID,
                                                               display: screen.frame)
                try requireNoOutline(beforeBack, label: "A-before-click-back")
                _ = try requireOriginalOverlay(fixture)
                try verifyPanelStack(fixture, overlayID: overlayID, panel: panel,
                                     at: panelPoint, below: scene.front, screen: screen)
                try click(at: blockedQuartz, known: &last) {
                    _ = try requireOriginalOverlay(fixture)
                    try verifyPanelStack(fixture, overlayID: overlayID, panel: panel,
                                         at: panelPoint, below: scene.front, screen: screen)
                }
                try assertWaiting(fixture, expectedOverlay: originalOverlay, step: "A-panel-over-window")
                let afterImage = try PanelOverlayStrip.capture(panelStrip, fixture: fixture,
                                                               overlay: originalOverlay, id: overlayID,
                                                               display: screen.frame)
                try requireNoOutline(afterImage, label: "A-after-click")
                let afterTarget = try PanelOverlayStrip.capture(targetStrip, fixture: fixture,
                                                                overlay: originalOverlay, id: overlayID,
                                                                display: screen.frame)
                try requireNoOutline(afterTarget, label: "A-after-click-target")
                let afterBack = try PanelOverlayStrip.capture(backStrip, fixture: fixture,
                                                              overlay: originalOverlay, id: overlayID,
                                                              display: screen.frame)
                try requireNoOutline(afterBack, label: "A-after-click-back")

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
                try fixture.clickWindow(at: scene.click, verifyPointer: true, checkTarget: scene.checkOrder)
                try waitForOutput(fixture, expectedOverlay: originalOverlay, step: "B-window-recovery")
                print("STEP_PASS name=B-window-recovery sameSession=true confirmed=1")
                try cancelOutput(fixture, step: "B-window-recovery")
                try fixture.expectClosed()
            }
        }
        print("STEP_PASS name=A-panel-over-window blocked=1 waiting=1 noOutline=1 output=0")
    }

    private static func runRoundC(fixture: RegionCaptureFixture, scene: WindowScene,
                                  screen: NSScreen, desktop: (appKit: CGPoint, quartz: CGPoint),
                                  panelCenter: CGPoint) throws {
        guard !scene.front.frame.contains(desktop.appKit), !scene.back.frame.contains(desktop.appKit),
              !fixture.gridFrame.contains(desktop.appKit) else {
            throw RunnerError.assertionFailed("C-panel-over-desktop expected=bare-desktop-point actual=\(desktop.appKit)")
        }
        try BlockingPanel.withPanel(center: panelCenter, screen: screen, point: desktop.appKit, below: nil) { panel in
            _ = try fixture.enterRegion(round: 2)
            let originalOverlay = try requireOriginalOverlay(fixture)
            try withPointer { last in
                try move(to: desktop.quartz, known: &last)
                let overlayID = try requireOverlayAt(fixture, point: desktop.quartz)
                try verifyPanelStack(fixture, overlayID: overlayID, panel: panel,
                                     at: desktop.appKit, below: nil, screen: screen)
                let panelStrip = panelEdgeStrip(for: panel, screen: screen)
                let beforeImage = try PanelOverlayStrip.capture(panelStrip, fixture: fixture,
                                                                overlay: originalOverlay, id: overlayID,
                                                                display: screen.frame)
                try requireNoOutline(beforeImage, label: "C-before-click")
                let targetStrip = edgeStrip(for: scene.front,
                                            appKitY: scene.front.frame.minY + 8, screen: screen)
                let backStrip = edgeStrip(for: scene.back, appKitY: scene.exposed.y, screen: screen)
                let beforeTarget = try PanelOverlayStrip.capture(targetStrip, fixture: fixture,
                                                                 overlay: originalOverlay, id: overlayID,
                                                                 display: screen.frame)
                try requireNoOutline(beforeTarget, label: "C-before-click-target")
                let beforeBack = try PanelOverlayStrip.capture(backStrip, fixture: fixture,
                                                               overlay: originalOverlay, id: overlayID,
                                                               display: screen.frame)
                try requireNoOutline(beforeBack, label: "C-before-click-back")
                _ = try requireOriginalOverlay(fixture)
                try verifyPanelStack(fixture, overlayID: overlayID, panel: panel,
                                     at: desktop.appKit, below: nil, screen: screen)
                try click(at: desktop.quartz, known: &last) {
                    _ = try requireOriginalOverlay(fixture)
                    try verifyPanelStack(fixture, overlayID: overlayID, panel: panel,
                                         at: desktop.appKit, below: nil, screen: screen)
                }
                try assertWaiting(fixture, expectedOverlay: originalOverlay, step: "C-panel-over-desktop")
                let afterImage = try PanelOverlayStrip.capture(panelStrip, fixture: fixture,
                                                               overlay: originalOverlay, id: overlayID,
                                                               display: screen.frame)
                try requireNoOutline(afterImage, label: "C-after-click")
                let afterTarget = try PanelOverlayStrip.capture(targetStrip, fixture: fixture,
                                                                overlay: originalOverlay, id: overlayID,
                                                                display: screen.frame)
                try requireNoOutline(afterTarget, label: "C-after-click-target")
                let afterBack = try PanelOverlayStrip.capture(backStrip, fixture: fixture,
                                                              overlay: originalOverlay, id: overlayID,
                                                              display: screen.frame)
                try requireNoOutline(afterBack, label: "C-after-click-back")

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
                try fixture.clickWindow(at: scene.click, verifyPointer: true, checkTarget: scene.checkOrder)
                try waitForOutput(fixture, expectedOverlay: originalOverlay, step: "D-window-recovery")
                print("STEP_PASS name=D-window-recovery sameSession=true confirmed=1")
                try cancelOutput(fixture, step: "D-window-recovery")
                try fixture.expectClosed()
            }
        }
        print("STEP_PASS name=C-panel-over-desktop blocked=1 waiting=1 noOutline=1 output=0")
    }

    private static func desktopPoint(screen: NSScreen, grid: CGRect, scene: WindowScene,
                                     panelCenter: CGPoint)
        throws -> (appKit: CGPoint, quartz: CGPoint) {
        let visible = screen.visibleFrame
        let appKit = CGPoint(x: scene.front.frame.maxX + 20, y: scene.front.frame.midY)
        let panelFrame = CGRect(x: panelCenter.x - 60, y: panelCenter.y - 48, width: 120, height: 96)
        guard visible.contains(panelFrame), visible.contains(appKit), !grid.contains(appKit),
              !scene.front.frame.contains(appKit), !scene.back.frame.contains(appKit),
              panelFrame.contains(appKit) else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=bare-desktop-point")
        }
        return (appKit, quartz(appKit, screen: screen))
    }

    private static func panelCenter(_ scene: WindowScene) -> CGPoint {
        CGPoint(x: scene.front.frame.maxX, y: scene.front.frame.midY)
    }

    private static func provePanelGeometry(center: CGPoint, scene: WindowScene, desktop: CGPoint) throws {
        let frame = CGRect(x: center.x - 60, y: center.y - 48, width: 120, height: 96)
        let windowPoint = CGPoint(x: scene.front.frame.maxX - 15, y: scene.front.frame.midY)
        guard frame.contains(windowPoint), frame.contains(desktop), scene.front.frame.contains(windowPoint),
              !scene.back.frame.contains(windowPoint), !scene.front.frame.contains(desktop),
              !scene.back.frame.contains(desktop),
              !frame.contains(scene.covered), !frame.contains(scene.exposed) else {
            throw RunnerError.assertionFailed("window-panel-occlusion invalid-cross-edge-geometry panel=\(frame) covered=\(scene.covered) exposed=\(scene.exposed)")
        }
        print("EVIDENCE GEOMETRY panel=\(frame) windowPoint=\(windowPoint) desktopPoint=\(desktop) covered=outside exposed=outside")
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

    private static func verifyPanelStack(_ fixture: RegionCaptureFixture, overlayID: CGWindowID,
                                         panel: BlockingPanel, at point: CGPoint, below: NSWindow?,
                                         screen: NSScreen) throws {
        guard panel.windowNumber == panel.originalNumber, panel.level == .floating,
              panel.isOnActiveSpace, !panel.ignoresMouseEvents, panel.frame.contains(point),
              NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == Int(overlayID),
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
            let quartzPoint = CGPoint(x: point.x, y: screen.frame.maxY - point.y)
            guard let records = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                           kCGNullWindowID) as? [[String: Any]] else {
                throw RunnerError.desktopBlocked("window-panel-occlusion expected=desktop-window-enumeration")
            }
            for record in records {
                guard (record[kCGWindowLayer as String] as? Int ?? 0) == 0,
                      let bounds = record[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: bounds) else { continue }
                guard !rect.contains(quartzPoint) else {
                    throw RunnerError.assertionFailed("window-panel-occlusion expected=excludeDesktopElements-bare-point actual=\(rect)")
                }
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
            let nodes = try windows.flatMap { try axSummary($0, fixture: fixture) }
            let canvasCount = nodes.filter { $0.role == kAXImageRole as String
                && $0.label == "Window screenshot canvas" }.count
            let sizeFields = nodes.filter { ["selection.width", "selection.height", "selection.lock", "scroll"].contains($0.identifier) }
            last = "windows=\(windows.count) same=\(same) ids=\(ids.sorted())"
            if same && canvasCount == 1 && sizeFields.isEmpty
                && (ids.contains("output.saveAs") || ids.contains("output.copy")) {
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
                    guard try fixture.attribute(cancel, kAXRoleAttribute) as? String == kAXButtonRole as String,
                          (try fixture.attribute(cancel, kAXEnabledAttribute, optional: true) as? Bool) != false else {
                        throw RunnerError.assertionFailed("\(step) expected=enabled-cancel-button")
                    }
                    var positionRaw: CFTypeRef?
                    var sizeRaw: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(cancel, kAXPositionAttribute as CFString, &positionRaw) == .success,
                          AXUIElementCopyAttributeValue(cancel, kAXSizeAttribute as CFString, &sizeRaw) == .success,
                          let positionRaw, let sizeRaw,
                          CFGetTypeID(positionRaw) == AXValueGetTypeID(),
                          CFGetTypeID(sizeRaw) == AXValueGetTypeID() else {
                        throw RunnerError.assertionFailed("\(step) expected=cancel-button-frame")
                    }
                    var position = CGPoint.zero
                    var size = CGSize.zero
                    guard AXValueGetValue(positionRaw as! AXValue, .cgPoint, &position),
                          AXValueGetValue(sizeRaw as! AXValue, .cgSize, &size) else {
                        throw RunnerError.assertionFailed("\(step) expected=cancel-button-frame")
                    }
                    var hit: AXUIElement?
                    let hitCode = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),
                                                                   Float(position.x + size.width / 2),
                                                                   Float(position.y + size.height / 2), &hit)
                    guard hitCode == .success, let hit, CFEqual(hit, cancel) else {
                        throw RunnerError.assertionFailed("\(step) expected=cancel-button-center-hit actual=\(hitCode.rawValue)")
                    }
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
        guard depth < 8 else { throw RunnerError.assertionFailed("AX tree depth exceeded") }
        var result = Set<String>()
        if let identifier = try fixture.attribute(element, kAXIdentifierAttribute, optional: true) as? String {
            result.insert(identifier)
        }
        var raw: CFTypeRef?
        let childCode = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &raw)
        if childCode == .noValue || childCode == .attributeUnsupported { return result }
        guard childCode == .success, let children = raw as? [AXUIElement] else {
            throw RunnerError.desktopBlocked("AX children read failed code=\(childCode.rawValue)")
        }
        for child in children {
            result.formUnion(try identifiers(child, fixture: fixture, depth: depth + 1))
        }
        return result
    }

    private static func findIdentifier(_ identifier: String, in element: AXUIElement,
                                       fixture: RegionCaptureFixture, depth: Int = 0) throws -> AXUIElement? {
        guard depth < 8 else { throw RunnerError.assertionFailed("AX tree depth exceeded") }
        if try fixture.attribute(element, kAXIdentifierAttribute, optional: true) as? String == identifier {
            return element
        }
        var raw: CFTypeRef?
        let childCode = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &raw)
        if childCode == .noValue || childCode == .attributeUnsupported { return nil }
        guard childCode == .success, let children = raw as? [AXUIElement] else {
            throw RunnerError.desktopBlocked("AX children read failed code=\(childCode.rawValue)")
        }
        for child in children {
            if let match = try findIdentifier(identifier, in: child, fixture: fixture, depth: depth + 1) {
                return match
            }
        }
        return nil
    }

    private struct AXNodeInfo {
        let identifier: String?
        let label: String?
        let role: String?
    }

    private static func axSummary(_ element: AXUIElement, fixture: RegionCaptureFixture,
                                  depth: Int = 0) throws -> [AXNodeInfo] {
        guard depth < 8 else { throw RunnerError.assertionFailed("AX tree depth exceeded") }
        var result = [AXNodeInfo(identifier: try fixture.attribute(element, kAXIdentifierAttribute, optional: true) as? String,
                                 label: try fixture.attribute(element, kAXDescriptionAttribute, optional: true) as? String
                                    ?? fixture.attribute(element, kAXTitleAttribute, optional: true) as? String,
                                 role: try fixture.attribute(element, kAXRoleAttribute, optional: true) as? String)]
        var raw: CFTypeRef?
        let childCode = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &raw)
        if childCode == .noValue || childCode == .attributeUnsupported { return result }
        guard childCode == .success, let children = raw as? [AXUIElement] else {
            throw RunnerError.desktopBlocked("AX children read failed code=\(childCode.rawValue)")
        }
        for child in children { result.append(contentsOf: try axSummary(child, fixture: fixture, depth: depth + 1)) }
        return result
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

    private static func click(at point: CGPoint, known: inout CGPoint,
                              afterObserve: () throws -> Void) throws {
        guard WindowRecoveryInput.idle(at: known), CGEvent(source: nil)?.location == known else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=known-pointer-before-click")
        }
        let before = WindowRecoveryInput.observe(.before)
        guard before.valid(original: point), WindowRecoveryInput.idle(at: point) else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=dual-source-idle-before-click")
        }
        try afterObserve()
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
        let eventCount = after.second.hid.activity.indices.filter { $0 != 4 && $0 != 5 }
        guard eventCount.allSatisfy({ index in
            after.second.hid.activity[index] &- before.first.hid.activity[index] == 0
                && after.second.combined.activity[index] &- before.first.combined.activity[index] == 0
        }) else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=no-unrelated-event-increment")
        }
        known = point
        print("EVIDENCE INPUT point=\(point) delivered=true hidDown=1 hidUp=1 combinedDown=1 combinedUp=1 buttons=0")
    }

    private static func requireNoOutline(_ image: CGImage, label: String) throws {
        guard let report = PanelOcclusionPixelEvidence.inspect(image),
              PanelOcclusionPixelEvidence.acceptsNoOutline(report) else {
            throw RunnerError.assertionFailed("\(label) expected=no-visible-outline actual=\(String(describing: PanelOcclusionPixelEvidence.inspect(image)))")
        }
        print("PIXEL_PASS name=\(label) yellow=0 green=0 opaque=\(report.opaquePixels)")
        print("EVIDENCE " + "PIXEL step=\(label) yellow=0 green=0 opaque=\(report.opaquePixels)")
    }

    private static func requireYellowOutline(_ image: CGImage, label: String) throws {
        guard let report = PanelOcclusionPixelEvidence.inspect(image),
              PanelOcclusionPixelEvidence.acceptsYellowOutline(report) else {
            throw RunnerError.assertionFailed("\(label) expected=yellow-hover-outline actual=\(String(describing: PanelOcclusionPixelEvidence.inspect(image)))")
        }
        print("PIXEL_PASS name=\(label) yellow=\(report.yellowPixels)")
        print("EVIDENCE " + "PIXEL step=\(label) yellow=\(report.yellowPixels) green=\(report.greenPixels)")
    }

}

@MainActor
private final class BlockingPanel: NSPanel {
    private(set) var originalNumber = 0

    static func withPanel(center: CGPoint, screen: NSScreen, point: CGPoint, below: NSWindow?,
                          _ body: (BlockingPanel) throws -> Void) throws {
        let frame = CGRect(x: center.x - 60, y: center.y - 48, width: 120, height: 96)
        guard screen.visibleFrame.contains(frame), NSApp.isActive,
              below.map({ $0.windowNumber > 0 && NSApp.window(withWindowNumber: $0.windowNumber) === $0
                  && NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == $0.windowNumber }) ?? true else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=active-fixture-and-owned-target point=\(point) frame=\(frame)")
        }
        let panel = BlockingPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        var policy: PanelLayerReadbackPolicy?
        try PanelLayerReadbackPolicy.withCleanup({
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.isOpaque = true
            panel.backgroundColor = NSColor(calibratedWhite: 0.18, alpha: 1)
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = false
            panel.contentView = NSView(frame: CGRect(origin: .zero, size: frame.size))
            // Order our own panel once. Never retry by activating or raising windows.
            panel.orderFront(nil)
            panel.originalNumber = panel.windowNumber
            guard let id = CGWindowID(exactly: panel.originalNumber), id > 0 else {
                throw RunnerError.desktopBlocked("floating-panel-top-layer invalid-appKitID=\(panel.originalNumber) point=\(point) frame=\(frame)")
            }
            let expected = PanelLayerReadbackPolicy(id: id, owner: getpid(),
                layer: Int(CGWindowLevelForKey(.floatingWindow)), level: NSWindow.Level.floating.rawValue,
                frame: frame, point: point, below: below?.windowNumber)
            policy = expected
            panel.display()
            CATransaction.flush()
            try panel.verifyPanel(expected, screen: screen)
            try body(panel)
        }, cleanup: {
            panel.orderOut(nil)
            panel.close()
            guard let policy else {
                throw RunnerError.desktopBlocked("floating-panel cleanup missing-original-id visible=\(panel.isVisible)")
            }
            try panel.verifyClosed(policy)
        })
    }

    private func record(_ id: CGWindowID) -> PanelRecord {
        PanelRecord(CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])
    }

    private func verifyPanel(_ expected: PanelLayerReadbackPolicy, screen: NSScreen) throws {
        var policy = expected
        let point = expected.point
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        var detail = ""
        for attempt in 1...40 {
            let sample = PanelLayerReadback(number: windowNumber, record: record(expected.id),
                level: level.rawValue, frame: frame,
                top: NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0),
                below: NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: originalNumber),
                visible: isVisible, activeSpace: isOnActiveSpace && self.screen == screen && NSApp.isActive,
                ownsWindow: NSApp.window(withWindowNumber: originalNumber) === self,
                ignoresMouse: ignoresMouseEvents)
            let state = policy.observe(sample)
            detail = "originalID=\(expected.id) expectedOwnerPID=\(expected.owner) expectedLayer=\(expected.layer)"
                + " expectedLevel=\(expected.level) expectedTop=\(originalNumber) expectedBelow=\(expected.below ?? 0)"
                + " point=\(point) expectedFrame=\(expected.frame) inFrame=\(sample.frame.contains(point))"
                + " appKitID=\(sample.number) \(sample.record)"
                + " level=\(sample.level) frame=\(sample.frame) top=\(sample.top) below=\(sample.below)"
                + " visible=\(sample.visible) activeSpace=\(sample.activeSpace) owned=\(sample.ownsWindow)"
                + " ignoresMouse=\(sample.ignoresMouse) state=\(state)"
            print("PANEL_READBACK attempt=\(attempt) \(detail)")
            if ProcessInfo.processInfo.systemUptime > deadline { break }
            if try state.confirmed(or: { RunnerError.desktopBlocked("floating-panel-top-layer reason=\($0) \(detail)") }) {
                print("EVIDENCE PANEL point=\(point) level=\(sample.level) window=\(originalNumber) below=\(expected.below ?? 0)")
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        throw RunnerError.desktopBlocked("floating-panel-top-layer timeout \(detail)")
    }

    private func verifyClosed(_ expected: PanelLayerReadbackPolicy) throws {
        var policy = expected
        // AppKit can invalidate windowNumber on close. Only query the saved ID.
        for attempt in 1...20 {
            let current = record(expected.id)
            let state = policy.cleanup(visible: isVisible, record: current)
            print("PANEL_CLEANUP attempt=\(attempt) originalID=\(expected.id) visible=\(isVisible) record=\(current) state=\(state)")
            if try state.confirmed(or: { RunnerError.desktopBlocked("floating-panel cleanup id=\(expected.id) reason=\($0)") }) {
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        throw RunnerError.desktopBlocked("floating-panel cleanup timeout id=\(expected.id)")
    }
}
