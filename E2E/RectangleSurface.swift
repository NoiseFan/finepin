import AppKit
import ApplicationServices
import ScreenCaptureKit

@available(macOS 15.2, *)
@MainActor
final class RectangleSurface {
    private let fixture: RegionCaptureFixture
    private let ax: StatusMenu
    private let screen: NSScreen
    private let palette: [RegionCopyFixture.RGB]
    private let window: AXUIElement
    private let id: CGWindowID
    private let canvas: AXUIElement?
    private let pointer: CGPoint
    private let display: CGRect
    private var editor: Bool { canvas != nil }

    init(_ fixture: RegionCaptureFixture, screen: NSScreen, palette: [RegionCopyFixture.RGB],
         editor: AXUIElement? = nil) throws {
        self.fixture = fixture
        self.screen = screen
        self.palette = palette
        display = screen.frame
        let menu = StatusMenu(process: fixture.process)
        ax = menu
        let windows = try fixture.captureWindows()
        guard windows.count == 1, let panel = windows.first,
              editor.map({ CFEqual($0, panel) }) ?? true,
              let pointer = CGEvent(source: nil)?.location,
              let bounds = try menu.onScreen(panel),
              let number = CGWindowID(exactly: NSWindow.windowNumber(
                at: CGPoint(x: bounds.midX, y: screen.frame.height - bounds.midY), belowWindowWithWindowNumber: 0)),
              number > 0 else { throw RunnerError.desktopBlocked("rectangle missing-single-window") }
        window = panel
        id = number
        self.pointer = pointer
        canvas = try editor.map { try Self.control("canvas", in: $0, ax: menu) }
        _ = try verify()
    }

    private static func control(_ key: String, in window: AXUIElement, ax: StatusMenu) throws -> AXUIElement {
        var found: [AXUIElement] = []
        func visit(_ node: AXUIElement, depth: Int) throws {
            guard depth > 0 else { throw RunnerError.desktopBlocked("rectangle AX-depth") }
            for child in try ax.children(node, allowLeaf: true) {
                let role = try ax.role(child)
                if role == kAXSheetRole { throw RunnerError.desktopBlocked("rectangle unexpected-sheet") }
                if role == kAXGroupRole || role == kAXToolbarRole || role == kAXScrollAreaRole {
                    try visit(child, depth: depth - 1)
                } else if key == "canvas" {
                    if role == kAXImageRole,
                       try ax.attribute(child, kAXDescriptionAttribute, optional: true) as? String == "Screenshot canvas" {
                        found.append(child)
                    }
                } else if try ax.attribute(child, kAXIdentifierAttribute, optional: true) as? String == key {
                    found.append(child)
                }
            }
        }
        try visit(window, depth: 8)
        var pid: pid_t = 0
        guard found.count == 1, let node = found.first,
              AXUIElementGetPid(node, &pid) == .success, pid == ax.process.processIdentifier,
              let owner = try ax.attribute(node, kAXWindowAttribute), CFEqual(owner, window) else {
            throw RunnerError.assertionFailed("rectangle expected=unique-owned-\(key) actual=\(found.count)")
        }
        return node
    }

    private func control(_ key: String) throws -> AXUIElement {
        try Self.control(key, in: window, ax: ax)
    }

    private func hit(_ point: CGPoint, exact: AXUIElement?) throws {
        var result: AXUIElement?
        var pid: pid_t = 0
        let location = CGPoint(x: point.x, y: display.height - point.y)
        guard NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0) == Int(id),
              AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &result) == .success,
              let result, AXUIElementGetPid(result, &pid) == .success, pid == fixture.process.processIdentifier,
              exact.map({ CFEqual($0, result) }) ?? true else {
            throw RunnerError.desktopBlocked("rectangle conflicting-hit point=\(point)")
        }
        if !CFEqual(result, window) {
            guard let owner = try ax.attribute(result, kAXWindowAttribute), CFEqual(owner, window) else {
                throw RunnerError.desktopBlocked("rectangle hit-owner")
            }
        }
    }

    private var visible: CGRect {
        let v = screen.visibleFrame
        return CGRect(x: v.minX, y: display.height - v.maxY, width: v.width, height: v.height)
    }

    @discardableResult
    private func verify() throws -> CGRect {
        try Task.checkCancellation()
        try StatusItemMenuE2E.requireDesktop()
        let panels = try fixture.captureWindows()
        var pid: pid_t = 0
        guard ProcessInfo.processInfo.environment["FINEPIN_AUTHORIZED_FIXTURE_DESKTOP"] == "1",
              CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess(), fixture.process.isRunning,
              NSScreen.screens == [screen], screen.frame == display, screen.backingScaleFactor == 1,
              panels.count == 1, CFEqual(panels[0], window),
              AXUIElementGetPid(window, &pid) == .success, pid == fixture.process.processIdentifier,
              let focus = try ax.attribute(ax.application, kAXFocusedWindowAttribute), CFEqual(focus, window),
              let app = try ax.attribute(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute),
              CFEqual(app, ax.application) || (!editor && NSApp.isActive && CFEqual(app, AXUIElementCreateApplication(getpid()))),
              let bounds = try ax.onScreen(window), editor ? visible.contains(bounds) : bounds == display,
              let entries = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              entries.count == 1, let entry = entries.first,
              entry[kCGWindowNumber as String] as? CGWindowID == id,
              entry[kCGWindowOwnerPID as String] as? pid_t == pid,
              entry[kCGWindowLayer as String] as? Int == (editor ? 0 : NSWindow.Level.screenSaver.rawValue),
              entry[kCGWindowIsOnscreen as String] as? Bool == true,
              let frame = entry[kCGWindowBounds as String] as? NSDictionary,
              CGRect(dictionaryRepresentation: frame) == bounds,
              WindowRecoveryInput.idle(at: pointer) else {
            throw RunnerError.desktopBlocked("rectangle lost-window-focus-input-or-geometry id=\(id)")
        }
        return bounds
    }

    private func viewport() throws -> RectangleViewport {
        let bounds = try verify()
        guard let canvas else { return try RectangleViewport(selection: fixture.selection, canvas: nil) }
        guard let frame = try ax.onScreen(canvas), bounds.contains(frame),
              let owner = try ax.attribute(canvas, kAXWindowAttribute), CFEqual(owner, window) else {
            throw RunnerError.desktopBlocked("rectangle missing-original-canvas")
        }
        return try RectangleViewport(selection: fixture.selection, canvas: frame)
    }

    func resize() throws {
        guard let canvas, let original = try ax.onScreen(canvas) else {
            throw RunnerError.desktopBlocked("rectangle resize-no-canvas")
        }
        let before = try verify()
        let prior = try viewport()
        // Preserve the actual toolbar width and request a smaller integral or
        // half-integral zoom, so the final 28 by -8 move lands on exact pixels.
        let zoom: CGFloat = prior.zoom > 2.05 ? 2 : 1.5
        var size = CGSize(width: before.width, height: before.height - original.height + 40 + 120 * zoom)
        guard size.height < before.height, visible.contains(CGRect(origin: before.origin, size: size)),
              let value = AXValueCreate(.cgSize, &size), try verify() == before else {
            throw RunnerError.desktopBlocked("rectangle resize-insufficient-room")
        }
        let result = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
        try ax.checkAccess(result, operation: "rectangle-resize")
        guard result == .success else { throw RunnerError.assertionFailed("rectangle resize=\(result.rawValue)") }
        var previous: CGRect?
        try ax.wait("rectangle-resize", expected: "smaller window and canvas zoom=\(zoom)") { actual -> Void? in
            guard let bounds = try self.ax.onScreen(self.window), let frame = try self.ax.onScreen(canvas) else { return nil }
            let current = try RectangleViewport(selection: self.fixture.selection, canvas: frame)
            actual = "before=\(before) after=\(bounds) canvas=\(frame) zoom=\(current.zoom)"
            defer { previous = frame }
            guard bounds.size == size, self.visible.contains(bounds), bounds.contains(frame),
                  frame.height < original.height, previous == frame, current.zoom == zoom, current.zoom < prior.zoom else { return nil }
            return ()
        }
        try verify()
    }

    func checkStyle() throws {
        try verify()
        guard try ax.attribute(control("tool.rectangle"), kAXValueAttribute, optional: true) as? String == "Selected",
              try ax.attribute(control("rectangle.red"), kAXValueAttribute, optional: true) as? String == "Selected",
              try ax.attribute(control("rectangle.width"), kAXValueAttribute) as? String == "4 px" else {
            throw RunnerError.desktopBlocked("rectangle expected=default-red-4px")
        }
    }

    func press(_ key: String) throws {
        let button = try control(key)
        var detail = ""
        guard ["undo", "redo", "tool.rectangle", "rectangle.black"].contains(key),
              try ax.role(button) == kAXButtonRole, try ax.attribute(button, kAXEnabledAttribute) as? Bool == true,
              let frame = try ax.onScreen(button), try verify().contains(frame),
              try ax.centerHits(button, frame: frame, actual: &detail) else {
            throw RunnerError.assertionFailed("rectangle expected=enabled-\(key) actual=\(detail)")
        }
        try hit(CGPoint(x: frame.midX, y: frame.midY), exact: button)
        let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
        try ax.checkAccess(result, operation: key)
        guard result == .success else { throw RunnerError.assertionFailed("rectangle \(key) AXPress=\(result.rawValue)") }
    }

    func drag(from start: CGPoint, through points: [CGPoint], held: ((Int) throws -> Void)? = nil) throws {
        let view = try viewport()
        let pid = fixture.process.processIdentifier
        guard let source = CGEventSource(stateID: .privateState) else { throw RunnerError.desktopBlocked("rectangle input-source") }
        func event(_ type: CGEventType, _ point: CGPoint) throws -> CGEvent {
            guard view.frame.contains(point),
                  let value = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            else { throw RunnerError.assertionFailed("rectangle invalid-input \(point)") }
            value.flags = []
            value.setIntegerValueField(.mouseEventClickState, value: 1)
            return value
        }
        let first = view.point(start)
        var up = try event(.leftMouseUp, first)
        try hit(first, exact: canvas)
        print("STEP_START name=rectangle-drag window=\(id) start=\(first) through=\(points.map(view.point))")
        try event(.leftMouseDown, first).postToPid(pid)
        defer {
            if fixture.process.isRunning {
                up.timestamp = DispatchTime.now().uptimeNanoseconds
                up.postToPid(pid)
            }
        }
        var last = first
        for (index, target) in points.map(view.point).enumerated() {
            for part in 1...4 {
                let point = CGPoint(x: last.x + (target.x-last.x)*CGFloat(part)/4,
                                    y: last.y + (target.y-last.y)*CGFloat(part)/4)
                guard try viewport() == view else { throw RunnerError.desktopBlocked("rectangle moved-during-drag") }
                try hit(point, exact: canvas)
                up = try event(.leftMouseUp, point)
                try event(.leftMouseDragged, point).postToPid(pid)
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            last = target
            try held?(index)
        }
    }

    func check(_ step: String, _ mark: CGRect?, undo: Bool, redo: Bool,
               drawing: Bool = false, selected: Bool = true) throws {
        let expected = "undo=\(undo) redo=\(redo) mark=\(String(describing: mark)) selected=\(mark != nil && selected)"
        try ax.wait("rectangle-\(step)", expected: expected, seconds: 8) { actual -> Void? in
            let view = try self.viewport()
            for (key, enabled) in [("undo", undo), ("redo", redo), ("output.saveAs", !drawing)] {
                let button = try self.control(key)
                let value = try self.ax.attribute(button, kAXEnabledAttribute) as? Bool
                actual = "\(key)=\(String(describing: value))"
                guard value == enabled else { return nil }
            }
            let bitmap = try self.capture(view)
            if let reason = bitmap.mismatch(view: view, editor: self.editor, cropped: self.fixture.selection.width == 184,
                                            mark: mark, selected: selected, palette: self.palette) {
                actual = "frame=\(view.frame) \(reason)"
                return nil
            }
            actual = "frame=\(view.frame) zoom=\(view.zoom) grid+stroke+feedback=matched"
            return ()
        }
    }
}

// Same display-filter approach as WindowOverlayStrip, scoped to an image area
// inside either the original panel or the resized editor. Never capture the display unfiltered.
@available(macOS 15.2, *)
private extension RectangleSurface {
    func capture(_ view: RectangleViewport) throws -> RectanglePixels {
        let bounds = try verify()
        let area = (editor ? view.frame.insetBy(dx: -16, dy: -4) : view.frame).integral
        guard bounds.contains(area), area.width <= 4096, area.height <= 4096 else {
            throw RunnerError.desktopBlocked("rectangle capture-area=\(area)")
        }
        try hit(CGPoint(x: area.midX, y: area.midY), exact: canvas)
        var reply: Result<CGImage, Error>?
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        let request = Task { @MainActor in
            do {
                let image = try await self.read(area, in: bounds, view: view)
                try Task.checkCancellation()
                reply = .success(image)
            } catch {
                guard !Task.isCancelled else { return }
                reply = .failure(error as? RunnerError ?? RunnerError.desktopBlocked("rectangle SCK=\((error as NSError).code)"))
            }
        }
        defer { request.cancel() }
        while reply == nil && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        guard let reply, ProcessInfo.processInfo.systemUptime <= deadline else {
            throw RunnerError.desktopBlocked("rectangle capture-timeout")
        }
        let image = try reply.get()
        guard try viewport() == view, try verify() == bounds else { throw RunnerError.desktopBlocked("rectangle stale-frame") }
        return try RectanglePixels(image, area: area)
    }

    func read(_ area: CGRect, in bounds: CGRect, view: RectangleViewport) async throws -> CGImage {
        let grid = try fixture.recoveryGrid()
        let local = try await SCShareableContent.currentProcess
        try verify()
        guard grid.isVisible, grid.isOnActiveSpace, grid.frame == display, grid.screen == screen,
              let own = local.windows.first(where: { Int($0.windowID) == grid.windowNumber }),
              own.owningApplication?.processID == getpid(), own.isOnScreen, own.frame == display else {
            throw RunnerError.desktopBlocked("rectangle lost-grid")
        }
        let above = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnlyAbove: own)
        try verify()
        let pid = fixture.process.processIdentifier
        guard let target = above.windows.first(where: { $0.windowID == id }),
              target.owningApplication?.processID == pid, target.isOnScreen, target.frame == bounds,
              above.displays.count == 1, let device = above.displays.first, device.frame == display,
              device.displayID == screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else { throw RunnerError.desktopBlocked("rectangle missing-target-window") }
        let filter = SCContentFilter(display: device, including: [target])
        filter.includeMenuBar = false
        guard filter.includedWindows.count == 1, let only = filter.includedWindows.first,
              only.windowID == id, only.owningApplication?.processID == pid,
              filter.pointPixelScale == 1, filter.contentRect == display, !filter.includeMenuBar else {
            throw RunnerError.desktopBlocked("rectangle filter-mismatch")
        }
        let config = SCStreamConfiguration()
        config.sourceRect = area
        config.width = Int(area.width)
        config.height = Int(area.height)
        config.destinationRect = CGRect(origin: .zero, size: area.size)
        config.scalesToFit = false
        config.captureResolution = .nominal
        config.showsCursor = false
        config.showMouseClicks = false
        config.ignoreShadowsDisplay = true
        config.ignoreShadowsSingleWindow = true
        config.includeChildWindows = false
        config.capturesAudio = false
        config.captureMicrophone = false
        guard config.sourceRect == area, !config.includeChildWindows, !config.showsCursor,
              try viewport() == view, try verify() == bounds else { throw RunnerError.desktopBlocked("rectangle unsafe-area") }
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}
