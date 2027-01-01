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

    static func runMemoryOnly() throws {
        try runMemoryChecks()
    }

    static func run(appURL: URL) throws {
        try runMemoryChecks()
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

        try RegionCaptureFixture.withCandidate(appURL: appURL, guardedSavePanel: true, strictCleanup: true) { fixture in
            _ = try fixture.prepareGrid(round: 1)
            try WindowScene.withWindows(fixture) { scene in
                let desktop = try desktopPoint(screen: screen, scene: scene)
                try runRoundA(fixture: fixture, scene: scene, screen: screen)
                try runRoundC(fixture: fixture, scene: scene, screen: screen, desktop: desktop)
            }
        }
    }

    private static func runRoundA(fixture: RegionCaptureFixture, scene: WindowScene,
                                  screen: NSScreen) throws {
        try BlockingPanel.withPanel(covering: scene.covered, screen: screen) {
            _ = try fixture.enterRegion(round: 1)
            try withPointer { original in
                try move(to: scene.covered)
                guard try fixture.hoverOverlay(at: scene.covered, above: scene.front) == nil else {
                    throw RunnerError.assertionFailed("A-panel-over-window expected=blocked-hit actual=underlying-window-visible")
                }
                try click(at: scene.covered)
                try assertWaiting(fixture, step: "A-panel-over-window")

                try move(to: scene.exposed)
                guard try fixture.hoverOverlay(at: scene.exposed, above: scene.back, stable: true) != nil else {
                    throw RunnerError.assertionFailed("B-window-recovery expected=back-window-hover actual=none")
                }
                try fixture.clickWindow(at: scene.exposed, checkTarget: scene.checkOrder)
                try waitForOutput(fixture, step: "B-window-recovery")
                print("STEP_PASS name=B-window-recovery sameSession=true confirmed=1")
                try cancelOutput(fixture, step: "B-window-recovery")
                try fixture.expectClosed()
                _ = original
            }
        }
        print("STEP_PASS name=A-panel-over-window blocked=1 waiting=1 output=0")
    }

    private static func runRoundC(fixture: RegionCaptureFixture, scene: WindowScene,
                                  screen: NSScreen, desktop: CGPoint) throws {
        try BlockingPanel.withPanel(covering: desktop, screen: screen) {
            _ = try fixture.enterRegion(round: 2)
            try withPointer { original in
                try move(to: desktop)
                guard try fixture.hoverOverlay(at: desktop, above: nil) == nil else {
                    throw RunnerError.assertionFailed("C-panel-over-desktop expected=blocked-hit actual=desktop-visible")
                }
                try click(at: desktop)
                try assertWaiting(fixture, step: "C-panel-over-desktop")

                try move(to: scene.exposed)
                guard try fixture.hoverOverlay(at: scene.exposed, above: scene.back, stable: true) != nil else {
                    throw RunnerError.assertionFailed("D-window-recovery expected=back-window-hover actual=none")
                }
                try fixture.clickWindow(at: scene.exposed, checkTarget: scene.checkOrder)
                try waitForOutput(fixture, step: "D-window-recovery")
                print("STEP_PASS name=D-window-recovery sameSession=true confirmed=1")
                try cancelOutput(fixture, step: "D-window-recovery")
                try fixture.expectClosed()
                _ = original
            }
        }
        print("STEP_PASS name=C-panel-over-desktop blocked=1 waiting=1 output=0")
    }

    private static func desktopPoint(screen: NSScreen, scene: WindowScene) throws -> CGPoint {
        let visible = screen.visibleFrame
        let candidates = [
            CGPoint(x: visible.minX + 80, y: visible.minY + 80),
            CGPoint(x: visible.maxX - 80, y: visible.minY + 80),
            CGPoint(x: visible.minX + 80, y: visible.maxY - 80)
        ]
        guard let point = candidates.first(where: { appKitPoint in
            let quartz = CGPoint(x: appKitPoint.x, y: screen.frame.maxY - appKitPoint.y)
            return visible.contains(appKitPoint)
                && !scene.front.frame.contains(appKitPoint)
                && !scene.back.frame.contains(appKitPoint)
                && quartz.x.isFinite && quartz.y.isFinite
        }) else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=exposed-desktop-point")
        }
        return CGPoint(x: point.x, y: screen.frame.maxY - point.y)
    }

    private static func assertWaiting(_ fixture: RegionCaptureFixture, step: String) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        var last = "unobserved"
        while ProcessInfo.processInfo.systemUptime < deadline {
            let windows = try fixture.captureWindows()
            let ids = try windows.reduce(into: Set<String>()) { result, window in
                result.formUnion(try identifiers(window, fixture: fixture))
            }
            last = "windows=\(windows.count) ids=\(ids.sorted())"
            if windows.count == 1 && ids.isDisjoint(with: blockedIdentifiers) {
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        throw RunnerError.assertionFailed("\(step) expected=original-picker-waiting-no-controls actual=\(last)")
    }

    private static func waitForOutput(_ fixture: RegionCaptureFixture, step: String) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        var last = "unobserved"
        while ProcessInfo.processInfo.systemUptime < deadline {
            let windows = try fixture.captureWindows()
            let ids = try windows.reduce(into: Set<String>()) { result, window in
                result.formUnion(try identifiers(window, fixture: fixture))
            }
            last = "windows=\(windows.count) ids=\(ids.sorted())"
            if ids.contains("output.saveAs") || ids.contains("output.copy") {
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        throw RunnerError.assertionFailed("\(step) expected=window-output-controls actual=\(last)")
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

    private static func withPointer(_ body: (CGPoint) throws -> Void) throws {
        guard let original = CGEvent(source: nil)?.location else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=readable-pointer")
        }
        defer {
            if CGWarpMouseCursorPosition(original) != .success {
                fputs("CLEANUP_FAILED window-panel-occlusion-pointer\n", stderr)
            }
        }
        try body(original)
    }

    private static func move(to point: CGPoint) throws {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                  mouseCursorPosition: point, mouseButton: .left) else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=move-event")
        }
        event.flags = []
        event.post(tap: .cghidEventTap)
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
    }

    private static func click(at point: CGPoint) throws {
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
        RunLoop.current.run(until: Date().addingTimeInterval(0.12))
    }

    private static func runMemoryChecks() throws {
        let window = CGRect(x: 70, y: 40, width: 100, height: 90)
        let covered = CGPoint(x: 80, y: 50)
        let exposed = CGPoint(x: 150, y: 70)
        let windowScenario = PanelOcclusionMemoryScenario(
            window: window, panel: CGRect(x: 60, y: 30, width: 50, height: 50))
        let desktopScenario = PanelOcclusionMemoryScenario(
            window: window, panel: CGRect(x: 0, y: 0, width: 40, height: 40))
        for (name, scenario, point) in [("window", windowScenario, covered),
                                        ("desktop", desktopScenario, CGPoint(x: 20, y: 20))] {
            let result = scenario.evaluate(at: point)
            guard result.hovered == nil, result.action == .ignored else {
                throw RunnerError.assertionFailed("memory-\(name) expected=blocked-no-hover-no-action actual=\(result)")
            }
        }
        let recovered = PanelOcclusionMemoryScenario(window: window, panel: nil).evaluate(at: exposed)
        guard recovered.hovered == window, recovered.action == .confirmed else {
            throw RunnerError.assertionFailed("memory-recovery expected=window-hover-and-confirm actual=\(recovered)")
        }
        print("STEP_PASS name=memory-panel-occlusion blockedWindow=1 blockedDesktop=1 recovered=1")
    }
}

private enum PanelOcclusionMemoryAction: Equatable { case ignored, confirmed }

private struct PanelOcclusionMemoryResult: CustomStringConvertible {
    let hovered: CGRect?
    let action: PanelOcclusionMemoryAction

    var description: String { "hovered=\(String(describing: hovered)) action=\(action)" }
}

private struct PanelOcclusionMemoryScenario {
    let window: CGRect
    let panel: CGRect?

    func evaluate(at point: CGPoint) -> PanelOcclusionMemoryResult {
        if panel?.contains(point) == true {
            return PanelOcclusionMemoryResult(hovered: nil, action: .ignored)
        }
        guard window.contains(point) else {
            return PanelOcclusionMemoryResult(hovered: nil, action: .ignored)
        }
        return PanelOcclusionMemoryResult(hovered: window, action: .confirmed)
    }
}

@MainActor
private final class BlockingPanel: NSPanel {
    static func withPanel(covering quartzPoint: CGPoint, screen: NSScreen,
                          _ body: () throws -> Void) throws {
        let appKitPoint = CGPoint(x: quartzPoint.x, y: screen.frame.maxY - quartzPoint.y)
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
        panel.contentView = NSView(frame: frame)
        panel.orderFrontRegardless()
        panel.display()
        defer {
            panel.orderOut(nil)
            panel.close()
            if panel.isVisible { fputs("CLEANUP_FAILED floating-panel\n", stderr) }
        }
        guard panel.isVisible, panel.windowNumber > 0, panel.level == .floating else {
            throw RunnerError.desktopBlocked("window-panel-occlusion expected=visible-floating-panel")
        }
        try body()
    }

    private init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
    }

    required init?(coder: NSCoder) { nil }
}
