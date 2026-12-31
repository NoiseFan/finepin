import AppKit

private final class RecoveryFront: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FrontMarker: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1).setFill()
        bounds.fill()
        NSColor(srgbRed: 0, green: 1, blue: 1, alpha: 1).setFill()
        CGRect(x: 36, y: 4, width: 24, height: 8).fill()
    }
}

@MainActor
final class RecoveryWindows {
    let layout: RecoveryLayout
    var overlap: CGPoint { layout.point(184) }
    var exposed: CGPoint { layout.point(40) }
    let back: NSWindow
    let front: NSWindow
    private let title = "Finepin Recovery Target"

    init(layout: RecoveryLayout) {
        self.layout = layout
        back = NSWindow(contentRect: layout.back, styleMask: .borderless, backing: .buffered, defer: false)
        front = RecoveryFront(contentRect: layout.front, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        front.title = title
        front.contentView = FrontMarker(frame: CGRect(origin: .zero, size: layout.front.size))
    }

    private var frontGeometry: Bool {
        return front.title == title && front.titleVisibility == .visible && front.styleMask.contains(.titled)
            && front.frame.height > layout.front.height && front.contentView is FrontMarker
            && front.contentRect(forFrameRect: front.frame) == layout.front
            && front.contentView?.bounds.size == layout.front.size
    }
    private var originalGrid = 0
    private var originalBack = 0
    private var originalFront = 0
    private(set) var frontClosed = false
    private var frontCloseSent = false
    private var backCloseSent = false
    let palette: [RegionCopyFixture.RGB] = [
        .init(red: 220, green: 38, blue: 38), .init(red: 23, green: 182, blue: 77),
        .init(red: 23, green: 85, blue: 212), .init(red: 238, green: 191, blue: 27)
    ]

    func withWindows(_ fixture: RegionCaptureFixture, body: () throws -> Void) throws {
        try WindowRecoveryE2E.withCleanup("recovery-windows", {
            try show(fixture)
            try body()
        }, cleanup: close)
        print("CLEANUP_PASS recovery-windows")
    }

    private func show(_ fixture: RegionCaptureFixture) throws {
        originalGrid = try fixture.recoveryGrid().windowNumber
        for window in [back, front] {
            window.isReleasedWhenClosed = false
            window.hasShadow = false
            window.animationBehavior = .none
            window.backgroundColor = window === back ? .blue : .magenta
            window.orderFront(nil)
            window.display()
        }
        originalBack = back.windowNumber
        originalFront = front.windowNumber
        guard originalBack > 0, originalFront > 0, originalBack != originalFront else {
            throw RunnerError.desktopBlocked("recovery-windows expected=distinct-owned-ids")
        }

        try fixture.expectClosed()
        var stable = 0
        for _ in 1...30 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.04))
            stable = try ready(fixture) ? stable + 1 : 0
            if stable == 2 {
                print("STEP_PASS name=recovery-pair front=\(originalFront) back=\(originalBack) overlap=\(overlap)")
                return
            }
        }
        throw RunnerError.desktopBlocked("recovery-windows expected=stable-ordered-owned-pair")
    }

    private func ready(_ fixture: RegionCaptureFixture) throws -> Bool {
        try StatusItemMenuE2E.requireDesktop()
        let display = layout.display
        guard fixture.process.isRunning, fixture.scale == 1, NSScreen.screens.count == 1,
              NSScreen.screens.first?.frame == display, NSEvent.pressedMouseButtons == 0,
              back.windowNumber == originalBack, front.windowNumber == originalFront else {
            throw RunnerError.desktopBlocked("recovery-windows expected=original-display-candidate-and-window-ids")
        }
        func inspect(_ window: NSWindow, _ expected: CGRect, _ point: CGPoint) throws -> Bool {
            let number = window.windowNumber
            let matches = try matchesFrame(number, expected)
            let local = CGPoint(x: point.x, y: display.maxY - point.y)
            let ownHit = NSWindow.windowNumber(at: local, belowWindowWithWindowNumber: 0) == number
            return matches && ownHit && NSApp.window(withWindowNumber: number) === window
                && window.isVisible && window.level == .normal && window.frame == expected
                && layout.visible.contains(window.frame)
        }
        let face = front.frameRect(forContentRect: layout.front)
        let point = CGPoint(x: overlap.x, y: display.maxY - overlap.y)
        return try frontGeometry && inspect(back, layout.back, exposed) && inspect(front, face, overlap)
            && NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: originalFront) == originalBack
    }

    private func matchesFrame(_ id: Int, _ frame: CGRect) throws -> Bool {
        guard let record = try ownedRecord(id), record[kCGWindowIsOnscreen as String] as? Bool == true,
              record[kCGWindowLayer as String] as? Int == NSWindow.Level.normal.rawValue,
              let bounds = record[kCGWindowBounds as String] as? NSDictionary else { return false }
        return CGRect(dictionaryRepresentation: bounds) == CGRect(x: frame.minX, y: layout.display.maxY - frame.maxY,
                                                                  width: frame.width, height: frame.height)
    }

    private func isOnScreen(_ number: Int) throws -> Bool {
        guard let record = try ownedRecord(number) else { return false }
        guard let visible = record[kCGWindowIsOnscreen as String] as? Bool else {
            throw RunnerError.desktopBlocked("recovery-window missing-onscreen-state")
        }
        return visible
    }

    // Only query numbers obtained from the two windows we created.
    private func ownedRecord(_ number: Int) throws -> [String: Any]? {
        guard let id = CGWindowID(exactly: number), id > 0,
              let records = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              records.count <= 1 else {
            throw RunnerError.desktopBlocked("recovery-window expected=readable-owned-record")
        }
        guard let record = records.first else { return nil }
        guard record[kCGWindowNumber as String] as? Int == number,
              record[kCGWindowOwnerPID as String] as? pid_t == getpid() else {
            throw RunnerError.desktopBlocked("recovery-window expected=unchanged-owner")
        }
        return record
    }

    var canCloseOriginalFront: Bool {
        !frontCloseSent && !frontClosed && front.isVisible && front.windowNumber == originalFront
            && NSApp.window(withWindowNumber: originalFront) === front
    }

    // Cleanup must never reissue the timed close, even if AppKit or
    // WindowServer still reports the original window while settling.
    func recordTimedClose() { frontCloseSent = true }

    func verifyTimedClose(phase: RecoveryPicker.ClosePhase, ax: StatusMenu, panelState: () throws -> String) throws {
        let start = DispatchTime.now().uptimeNanoseconds
        var streak = CloseStability()
        try ax.wait("postconfirm-close-\(phase.rawValue)", expected: "original-front-gone-and-back-live-twice",
                    seconds: 2) { actual -> Void? in
            // Invalidate the pending pair on a transient AX read error too.
            var complete = false
            defer { if !complete { streak.interrupt() } }
            let frontVisible = front.isVisible
            let backVisible = back.isVisible
            let sameBack = back.windowNumber == originalBack && NSApp.window(withWindowNumber: originalBack) === back
            let frontLive = try isOnScreen(originalFront)
            let backLive = try isOnScreen(originalBack)
            let focus = try panelState()
            let done = streak.observe(
                sent: frontCloseSent, frontVisible: frontVisible, frontOnScreen: frontLive,
                sameBack: sameBack, backVisible: backVisible, backOnScreen: backLive,
                elapsed: DispatchTime.now().uptimeNanoseconds - start
            )
            complete = true
            actual = "frontVisible=\(frontVisible) frontOnScreen=\(frontLive) backVisible=\(backVisible)"
                + " backOnScreen=\(backLive) backSame=\(sameBack) \(focus) stable=\(streak.count)"
            return done ? () : nil
        }
        frontClosed = true
    }

    func checkPair(below id: CGWindowID) throws {
        let exposedPoint = CGPoint(x: exposed.x, y: layout.display.height - exposed.y)
        let overlapPoint = CGPoint(x: overlap.x, y: layout.display.height - overlap.y)
        guard back.windowNumber == originalBack, NSApp.window(withWindowNumber: originalBack) === back,
              back.frame == layout.back, back.isVisible, back.level == .normal,
              NSWindow.windowNumber(at: exposedPoint, belowWindowWithWindowNumber: Int(id)) == originalBack else {
            throw RunnerError.desktopBlocked("recovery-pair expected=original-back")
        }
        if frontClosed {
            try checkRetryTarget(below: Int(id))
        } else {
            guard front.windowNumber == originalFront, NSApp.window(withWindowNumber: originalFront) === front,
                  frontGeometry, front.isVisible, front.level == .normal,
                  NSWindow.windowNumber(at: overlapPoint, belowWindowWithWindowNumber: Int(id)) == originalFront,
                  NSWindow.windowNumber(at: overlapPoint, belowWindowWithWindowNumber: originalFront) == originalBack else {
                throw RunnerError.desktopBlocked("recovery-pair expected=original-front-over-back")
            }
        }
    }

    private var samplePoints: [CGPoint] {
        [exposed, overlap].map { CGPoint(x: $0.x, y: layout.display.height - $0.y) }
    }

    // Diagnostics consume only the original opaque samples.
    func hitFlags(_ hit: Int) -> String {
        "back=\(hit == originalBack) grid=\(hit == originalGrid) front=\(hit == originalFront)"
    }

    private func hitSummary(_ hits: [Int]) -> String {
        zip(["exposed", "overlap"], hits).map { "\($0)={\(hitFlags($1))}" }.joined(separator: " ")
    }

    private func verifyBack() throws {
        guard frontClosed, frontCloseSent, !front.isVisible, try !isOnScreen(originalFront),
              !backCloseSent, back.windowNumber == originalBack, NSApp.window(withWindowNumber: originalBack) === back,
              back.isVisible, back.isOnActiveSpace, !back.hasShadow, back.styleMask == .borderless,
              back.frame == layout.back, back.level == .normal,
              try matchesFrame(originalBack, layout.back) else {
            throw RunnerError.desktopBlocked("retry expected=original-closed-front-and-owned-back")
        }
    }

    func prepareNextSession(_ fixture: RegionCaptureFixture, pid: pid_t, displayID: CGDirectDisplayID) throws {
        try fixture.expectClosed()
        let grid = try fixture.recoveryGrid()
        guard let pointer = CGEvent(source: nil)?.location else { throw RunnerError.desktopBlocked("retry-pointer-unreadable") }
        var lastTop = [Int]()
        func order() throws -> RecoveryOrder {
            try verifyBack()
            guard fixture.process.isRunning, fixture.process.processIdentifier == pid,
                  let windows = try fixture.attribute(fixture.application, kAXWindowsAttribute) as? [AXUIElement],
                  windows.isEmpty, try fixture.recoveryGrid() === grid, grid.windowNumber == originalGrid,
                  grid.frame == layout.display, fixture.scale == 1,
                  grid.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID == displayID,
                  grid.screen?.visibleFrame == layout.visible, grid.isKeyWindow, NSApp.isActive, !back.isKeyWindow,
                  let focus = try fixture.attribute(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute),
                  CFEqual(focus, AXUIElementCreateApplication(getpid())),
                  try matchesFrame(originalGrid, layout.display),
                  WindowRecoveryInput.idle(at: pointer) else {
                throw RunnerError.desktopBlocked("retry expected=closed-candidate-and-original-focused-grid")
            }
            func hits(below id: Int) -> [Int] {
                samplePoints.map { NSWindow.windowNumber(at: $0, belowWindowWithWindowNumber: id) }
            }
            let top = hits(below: 0)
            let below: [Int]
            if top == [originalGrid, originalGrid] { below = hits(below: originalGrid) }
            else if top == [originalBack, originalBack] { below = hits(below: originalBack) }
            else { throw RunnerError.desktopBlocked("retry unknown-or-mixed-top \(hitSummary(top))") }
            lastTop = hits(below: 0)
            let result = RecoveryOrder.inspect(back: originalBack, grid: originalGrid, top: top, below: below, final: lastTop)
            guard result != .blocked else {
                throw RunnerError.desktopBlocked("retry unverified-adjacent-pair top=\(hitSummary(top))"
                    + " below=\(hitSummary(below)) final=\(hitSummary(lastTop))")
            }
            return result
        }
        let initial = try order()
        if initial == .gridAbove {
            guard try order() == .gridAbove else { throw RunnerError.desktopBlocked("retry-order-changed") }
            back.order(.above, relativeTo: originalGrid)
        }
        for _ in 0..<2 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.04))
            guard try order() == .ready else {
                throw RunnerError.desktopBlocked("retry expected=back-over-grid \(hitSummary(lastTop))")
            }
        }
        print("STEP_PASS name=retry-order restored=\(initial == .gridAbove) stable=2 \(hitSummary(lastTop))")
    }

    func updateBack(below picker: CGWindowID, colors: [RegionCopyFixture.RGB]? = nil) throws {
        try verifyBack()
        try checkPair(below: picker)
        // A frozen crop, a partial result or a cached capture cannot contain
        // this new grid and its asymmetric marker, including the old overlap.
        let view = RetryGrid(frame: CGRect(origin: .zero, size: back.frame.size))
        view.palette = colors ?? palette
        back.contentView = view
        back.display()
        CATransaction.flush()
        try verifyBack()
        try checkPair(below: picker)
        guard back.contentView === view, view.bounds.size == layout.back.size else {
            throw RunnerError.desktopBlocked("retry-grid-content-changed")
        }
    }

    func checkRetryTarget(below number: Int) throws {
        let point = CGPoint(x: overlap.x, y: layout.display.height - overlap.y)
        guard frontClosed, !front.isVisible, try !isOnScreen(originalFront), back.isVisible,
              !back.hasShadow, back.styleMask == .borderless, back.contentView?.bounds.size == layout.back.size,
              back.frame == layout.back, back.windowNumber == originalBack,
              NSApp.window(withWindowNumber: originalBack) === back,
              NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: number) == originalBack else {
            throw RunnerError.desktopBlocked("retry expected=original-back-at-overlap")
        }
    }

    private func close() -> Bool {
        if !frontCloseSent && front.isVisible {
            print("CLEANUP_ONLY recovery-front no-confirmation-close=true")
            frontCloseSent = true
            front.close()
        }
        if !backCloseSent && back.isVisible {
            backCloseSent = true
            back.close()
        }
        guard !front.isVisible, !back.isVisible, originalFront > 0, originalBack > 0 else { return false }
        for _ in 0..<20 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.025))
            if (try? isOnScreen(originalFront)) == false, (try? isOnScreen(originalBack)) == false {
                return !front.isVisible && !back.isVisible
            }
        }
        return false
    }
}

private final class RetryGrid: NSView {
    var palette: [RegionCopyFixture.RGB] = []

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        Self.paint(context, palette: palette)
    }

    static func paint(_ context: CGContext, palette: [RegionCopyFixture.RGB]) {
        // Match RegionSavePNGE2E's crop, with its origin 85 left and 53 above the split.
        let tiles: [CGRect] = [
            .init(x: 0, y: 91, width: 85, height: 53), .init(x: 85, y: 91, width: 139, height: 53),
            .init(x: 0, y: 0, width: 85, height: 91), .init(x: 85, y: 0, width: 139, height: 91),
            .init(x: 32, y: 111, width: 13, height: 9)
        ]
        for (frame, color) in zip(tiles, palette + palette.suffix(1)) {
            context.setFillColor(CGColor(srgbRed: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255,
                                          blue: CGFloat(color.blue) / 255, alpha: 1))
            context.fill(frame)
        }
    }
}
