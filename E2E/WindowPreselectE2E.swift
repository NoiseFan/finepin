import AppKit

@MainActor
enum WindowPreselectE2E {
    static func run(appURL: URL) throws {
        guard #available(macOS 15.2, *),
              ProcessInfo.processInfo.environment["FINEPIN_AUTHORIZED_FIXTURE_DESKTOP"] == "1",
              CGPreflightScreenCaptureAccess(), NSScreen.screens.count == 1,
              let screen = NSScreen.screens.first, screen.backingScaleFactor == 1,
              screen.frame == CGRect(x: 0, y: 0, width: 3840, height: 2160) else {
            throw RunnerError.desktopBlocked("window-hover requires=macOS-15.2,isolated-3840x2160-1x,runner-recording")
        }
        let name = "Overlap-\(UUID().uuidString).png"
        var saved: Data?
        try RegionCaptureFixture.withCandidate(appURL: appURL, guardedSavePanel: true, afterExit: { directory in
            guard let saved else { throw RunnerError.assertionFailed("hover-save missing-output") }
            try RegionSavePNGE2E.checkDirectory(directory, previous: [name: saved], newName: nil)
            print("STEP_PASS name=hover-after-exit unchanged=1")
        }) { fixture in
            try fixture.verifyOutputDirectory()
            try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: [:], newName: nil)
            _ = try fixture.prepareGrid(round: 1)
            try WindowScene.withWindows(fixture) { scene in
                let band = try HoverBand.prepare(scene, height: fixture.displaySize.height)
                _ = try fixture.enterRegion(round: 1)
                let probe = try OverlapProbe(fixture: fixture, scene: scene, band: band)
                try probe.followPathAndClick()
                let (panel, size) = try fixture.openWindowSavePanel()
                saved = try RegionSavePNGE2E.savePNG(fixture, panel: panel, name: name, previous: [:]) { png in
                    try WindowPNG.verify(png, canvasSize: size, target: scene.target)
                }
            }
        }
    }
}

private final class CoverReference: NSView {
    private(set) var drawCount = 0
    private(set) var lastDirtyRect = CGRect.zero

    override func draw(_ dirtyRect: NSRect) {
        drawCount += 1
        lastDirtyRect = dirtyRect
        NSColor(srgbRed: 0, green: 1, blue: 1, alpha: 1).setFill()
        bounds.fill()
    }
}

private extension HoverBand {
    @MainActor
    static func prepare(_ scene: WindowScene, height: CGFloat) throws -> Self {
        let content = scene.back.contentRect(forFrameRect: scene.back.frame)
        let cover = scene.front.contentRect(forFrameRect: scene.front.frame)
        let blue = scene.target.markers[2].point
        let band = try Self(rear: content, cover: cover,
                            blue: CGPoint(x: content.minX + blue.x, y: content.maxY - blue.y),
                            covered: scene.covered, screenHeight: height)
        let patch = band.referenceFrame
        guard let view = scene.front.contentView, cover.contains(patch), !scene.back.frame.intersects(patch),
              !patch.contains(scene.covered), scene.back.frame.maxX == content.maxX,
              scene.front.frame.minX == cover.minX else {
            throw RunnerError.desktopBlocked("hover-reference expected=front-only-content")
        }
        let front = scene.front
        let frontID = front.windowNumber, rearID = scene.back.windowNumber
        let frontFrame = front.frame
        let hitPoint = CGPoint(x: patch.minX + 1, y: patch.midY)
        let initialHit = NSWindow.windowNumber(at: hitPoint, belowWindowWithWindowNumber: 0) == frontID
        let requested = view.convert(front.convertFromScreen(patch), from: nil)
        let marker = CoverReference(frame: requested)
        view.addSubview(marker)
        front.display()

        func observe() -> (ready: Bool, detail: String) {
            let bounds = marker.bounds, visible = marker.visibleRect
            // AppKit may report the parent's visible area in marker coordinates.
            // Require every point of the marker, without rounding away clipping.
            let visibleOK = [bounds, visible].allSatisfy { rect in
                rect.origin.x.isFinite && rect.origin.y.isFinite && !rect.isInfinite
                    && rect.size.width.isFinite && rect.size.height.isFinite
                    && rect.size.width > 0 && rect.size.height > 0
            } && visible.contains(bounds)
            let hidden = marker.isHiddenOrHasHiddenAncestor
            let windowOK = marker.window === front
            let parentOK = marker.superview === view && front.contentView === view && view.window === front
            let frontOK = frontID > 0 && front.windowNumber == frontID && NSApp.window(withWindowNumber: frontID) === front
            let rearOK = rearID > 0 && scene.back.windowNumber == rearID && NSApp.window(withWindowNumber: rearID) === scene.back
            let windowRect = marker.convert(bounds, to: nil)
            let screenRect = front.convertToScreen(windowRect)
            let inverse = marker.convert(front.convertFromScreen(patch), from: nil)
            let backing = front.convertToBacking(windowRect)
            let rounded = CGPoint(x: backing.minX.rounded(), y: backing.minY.rounded())
            let residual = CGPoint(x: backing.minX - rounded.x, y: backing.minY - rounded.y)
            let delta = CGPoint(x: screenRect.minX - patch.minX, y: screenRect.minY - patch.minY)
            // Compare physical hits only to our two original IDs. Do not fetch
            // or report the identity or properties of any intervening window.
            let patchHit = NSWindow.windowNumber(at: hitPoint, belowWindowWithWindowNumber: 0) == frontID
            let coveredHit = NSWindow.windowNumber(at: scene.covered, belowWindowWithWindowNumber: 0) == frontID
            let exposedHit = NSWindow.windowNumber(at: scene.exposed, belowWindowWithWindowNumber: 0) == rearID
            let frameOK = front.frame == frontFrame && scene.back.frame == scene.target.frame
            let ready = windowOK && !hidden && visibleOK && screenRect == patch && patchHit
                && parentOK && frontOK && rearOK && frameOK && front.isVisible && scene.back.isVisible
                && coveredHit && exposedHit && marker.frame == requested && inverse == bounds
            let detail = [
                "windowOK=\(windowOK) parentOK=\(parentOK) frontOwned=\(frontOK) rearOwned=\(rearOK) hidden=\(hidden)",
                "front=\(front.frame) rear=\(scene.back.frame) framesOK=\(frameOK) visible=\(front.isVisible),\(scene.back.isVisible)",
                "contentFrame=\(view.frame) contentBounds=\(view.bounds) contentVisible=\(view.visibleRect) flipped=\(view.isFlipped)",
                "requested=\(requested) frame=\(marker.frame) frameOK=\(marker.frame == requested)",
                "bounds=\(bounds) visibleRect=\(visible) visibleOK=\(visibleOK)",
                "windowRect=\(windowRect) screenRect=\(screenRect) patch=\(patch) screenOK=\(screenRect == patch)",
                "inverse=\(inverse) inverseOK=\(inverse == bounds) originDelta=\(delta) integral=\(screenRect.integral)",
                "scale=\(front.backingScaleFactor) backing=\(backing) roundedOrigin=\(rounded) residual=\(residual)",
                "hitAppKit=\(hitPoint) initialHitFront=\(initialHit) patchHitFront=\(patchHit) coveredHitFront=\(coveredHit) exposedHitRear=\(exposedHit)",
                "contentLayout=\(view.needsLayout) markerLayout=\(marker.needsLayout) needsDisplay=\(marker.needsDisplay)",
                "draws=\(marker.drawCount) lastDirtyRect=\(marker.lastDirtyRect)"
            ].joined(separator: " ")
            return (ready, detail)
        }

        // Preserve the original immediate read before flushing deferred AppKit
        // layout. The two later samples must agree without repeated layout calls.
        let first = observe()
        func log(_ phase: String, _ state: (ready: Bool, detail: String), stable: Int) {
            let line = "HOVER_REFERENCE phase=\(phase) ready=\(state.ready) stable=\(stable) \(state.detail)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        log("first", first, stable: 0)
        view.layoutSubtreeIfNeeded()
        front.displayIfNeeded()
        var previous: (ready: Bool, detail: String)?
        var stable = 0
        for index in 1...30 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            let state = observe()
            stable = state.ready ? (previous?.ready == true && previous?.detail == state.detail ? stable + 1 : 1) : 0
            if previous?.detail != state.detail || stable == 2 || index == 30 {
                log("read-\(index)", state, stable: stable)
            }
            previous = state
            if stable == 2 { break }
        }
        guard stable == 2 else {
            throw RunnerError.desktopBlocked("hover-reference expected=two-stable-complete-reads actual=\(stable)")
        }
        try scene.checkOrder(below: 0)
        print("STEP_PASS name=hover-reference frontAppKit=\(patch) stripQuartz=\(band.rect)")
        return band
    }
}

// Quartz points. Enter from the grid on the right. The second approach
// retraces the left crossing from the exposed rear point, without a reset.
private struct HoverPath {
    let grid: [CGPoint]
    let toFront: [CGPoint]
    let toRear: [CGPoint]
    let backToFront: [CGPoint]

    init(front: CGRect, overlap: CGPoint, exposed: CGPoint) {
        let right = front.maxX, left = front.minX, y = overlap.y
        grid = [224, 192, 160].map { CGPoint(x: right + CGFloat($0), y: y) }
        toFront = [120, 80, 40, 8, -8, -20, -56, -88, -120].map {
            CGPoint(x: right + CGFloat($0), y: y)
        } + [overlap]
        let exit = CGPoint(x: left - 8, y: y)
        toRear = [CGPoint(x: left + 32, y: y), CGPoint(x: left + 8, y: y), exit] + (1...6).map {
            let fraction = CGFloat($0) / 6
            return CGPoint(x: (exit.x + (exposed.x - exit.x) * fraction).rounded(),
                           y: (exit.y + (exposed.y - exit.y) * fraction).rounded())
        }
        // Already at exposed. Omit it, then finish exactly at the original overlap.
        backToFront = Array(toRear.dropLast().reversed()) + [overlap]
    }
}

@MainActor
private struct OverlapProbe {
    let fixture: RegionCaptureFixture
    let scene: WindowScene
    let band: HoverBand
    let panel: AXUIElement
    let id: CGWindowID
    let front: CGRect
    let path: HoverPath

    init(fixture: RegionCaptureFixture, scene: WindowScene, band: HoverBand) throws {
        let overlap = CGPoint(x: scene.covered.x, y: fixture.displaySize.height - scene.covered.y)
        let path = HoverPath(front: scene.front.frame, overlap: overlap, exposed: scene.click)
        let panels = try fixture.captureWindows()
        guard panels.count == 1, let panel = panels.first, let start = path.grid.first,
              let number = try fixture.hoverOverlay(at: start, above: nil, stable: true),
              let id = CGWindowID(exactly: number), id != kCGNullWindowID else {
            throw RunnerError.desktopBlocked("window-hover expected=original-overlay-over-grid")
        }
        self.fixture = fixture
        self.scene = scene
        self.band = band
        self.panel = panel
        self.id = id
        self.front = scene.front.frame
        self.path = path
    }

    func followPathAndClick() throws {
        guard let original = CGEvent(source: nil)?.location else {
            throw RunnerError.desktopBlocked("window-hover missing-pointer")
        }
        var last = original
        func restore() -> Bool {
            if last == original { return true }
            return CGEvent(source: nil)?.location == last && NSEvent.pressedMouseButtons == 0
                && CGWarpMouseCursorPosition(original) == .success
        }
        do {
            try move(path.grid, last: &last)
            try checkFrames(.grid, at: last, round: 0)
            for round in 1...2 {
                try move(round == 1 ? path.toFront : path.backToFront, last: &last)
                try checkFrames(.front, at: last, round: round)
                try move(path.toRear, last: &last)
                try checkFrames(.rear, at: last, round: round)
            }
            guard last == scene.click else { throw RunnerError.assertionFailed("window-hover wrong-click-point") }
            try fixture.clickWindow(at: scene.click) { number in
                guard number == Int(id) else { throw RunnerError.desktopBlocked("hover-panel-changed") }
                try verify(at: scene.click, pointer: scene.click)
            }
        } catch {
            if !restore() { fputs("CLEANUP_FAILED hover-pointer\n", stderr) }
            throw error
        }
        guard restore() else { throw RunnerError.assertionFailed("CLEANUP_FAILED hover-pointer") }
    }

    private func verify(at point: CGPoint, pointer: CGPoint) throws {
        let location = CGPoint(x: point.x, y: fixture.displaySize.height - point.y)
        let backing = front.contains(location) ? scene.front : (scene.back.frame.contains(location) ? scene.back : nil)
        let modifiers: CGEventFlags = [.maskShift, .maskAlternate, .maskCommand, .maskControl, .maskSecondaryFn]
        guard scene.front.frame == front, CGPreflightScreenCaptureAccess(),
              try fixture.hoverOverlay(at: point, above: backing) == Int(id),
              CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty,
              CGEventSource.flagsState(.hidSystemState).intersection(modifiers).isEmpty,
              NSEvent.pressedMouseButtons == 0, CGEvent(source: nil)?.location == pointer else {
            throw RunnerError.desktopBlocked("window-hover expected=idle-bound-path point=\(point)")
        }
        try scene.checkOrder(below: Int(id))
    }

    private func move(_ points: [CGPoint], last: inout CGPoint) throws {
        for point in points {
            try verify(at: point, pointer: last)
            guard let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                      mouseCursorPosition: point, mouseButton: .left) else {
                throw RunnerError.desktopBlocked("window-hover missing-move")
            }
            event.flags = []
            event.post(tap: .cghidEventTap)
            last = point
            RunLoop.current.run(until: Date().addingTimeInterval(0.025))
            try verify(at: point, pointer: last)
        }
    }

    private func checkFrames(_ target: HoverBand.Target, at point: CGPoint, round: Int) throws {
        let location = CGPoint(x: point.x, y: fixture.displaySize.height - point.y)
        let expected: Bool
        switch target {
        case .grid: expected = !front.contains(location) && !scene.back.frame.contains(location)
        case .front: expected = location == scene.covered && front.contains(location) && scene.back.frame.contains(location)
        case .rear: expected = location == scene.exposed && !front.contains(location) && scene.back.frame.contains(location)
        }
        guard expected else { throw RunnerError.desktopBlocked("window-hover invalid-stage-point") }
        var prior: String?
        for frame in 1...2 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            try verify(at: point, pointer: point)
            let image = try WindowOverlayStrip.capture(band.rect, fixture: fixture, overlay: panel,
                                                       id: id, above: scene.front)
            try verify(at: point, pointer: point)
            var actual = ""
            let matches = try band.matches(image, target: target, actual: &actual)
            let detail = "round=\(round) target=\(target) frame=\(frame) point=\(point) pid=\(fixture.process.processIdentifier) window=\(id) \(actual)"
            guard matches, prior == nil || prior == actual else {
                throw RunnerError.assertionFailed("window-hover expected=two-consistent-frames \(detail)")
            }
            print("HOVER_FRAME \(detail)")
            prior = actual
        }
    }
}

// A single 40-row strip crosses the front left edge and the rear right
// edge below both magnifier placements. Every pixel belongs to the scene.
private struct HoverBand {
    enum Target { case grid, front, rear }
    let rect: CGRect
    let referenceFrame: CGRect
    private let frontX: Int
    private let rearX: Int
    private let bluePoint: CGPoint
    private let blackPoint: CGPoint

    init(rear: CGRect, cover: CGRect, blue: CGPoint, covered: CGPoint, screenHeight: CGFloat) throws {
        let strip = CGRect(x: blue.x - 4, y: covered.y - 36, width: rear.maxX - blue.x + 8, height: 40)
        // The last four columns are outside the rear window. Leave x and
        // x+1 for its stroke and guard pixel. Only x+2 and x+3 sample cyan.
        let reference = CGRect(x: rear.maxX + 2, y: strip.midY - 8, width: 14, height: 16)
        let left = CGRect(x: strip.minX, y: strip.minY, width: cover.minX - strip.minX, height: 40)
        let right = CGRect(x: cover.minX, y: strip.minY, width: strip.maxX - cover.minX, height: 40)
        guard strip == strip.integral, strip.width <= 512, strip.width >= 40, screenHeight.isFinite,
              rear.contains(left), cover.contains(right), cover.contains(reference), left.insetBy(dx: 3, dy: 3).contains(blue),
              rear.intersection(cover).intersection(strip).insetBy(dx: 3, dy: 3).contains(covered),
              blue.x + 6 < cover.minX, cover.minX + 12 < rear.maxX, rear.maxX + 4 <= cover.maxX else {
            throw RunnerError.desktopBlocked("window-hover expected=bounded-strip-over-two-test-windows")
        }
        rect = CGRect(x: strip.minX, y: screenHeight - strip.maxY, width: strip.width, height: strip.height)
        referenceFrame = reference
        frontX = Int(cover.minX - strip.minX)
        rearX = Int(rear.maxX - strip.minX)
        bluePoint = CGPoint(x: blue.x - strip.minX, y: strip.maxY - blue.y)
        blackPoint = CGPoint(x: covered.x - strip.minX, y: strip.maxY - covered.y)
    }

    func matches(_ image: CGImage, target: Target, actual: inout String) throws -> Bool {
        let width = image.width, height = image.height
        let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard width == Int(rect.width), height == 40, frontX >= 2, rearX + 3 < width, frontX < rearX,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space, bitmapInfo: format),
              let data = context.data else {
            throw RunnerError.desktopBlocked("window-hover expected=\(rect.size)-sRGB actual=\(width)x\(height)")
        }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        defer { withExtendedLifetime(context) {} }
        guard (0..<(width * height)).contains(where: { pixels[4 * $0 + 3] != 0 }) else {
            throw RunnerError.desktopBlocked("window-hover unavailable=transparent-panel-image")
        }
        func yellow(_ x: Int, _ y: Int) -> Bool {
            let pixel = pixels + 4 * (y * width + x)
            return pixel[0] >= 190 && pixel[1] >= 145 && pixel[2] <= 95 && pixel[3] == 255
        }
        // Both crossings are on black or the rear window's dark background.
        // A stale green selection or a transparent gap is not a cleared edge.
        func background(_ x: Int, _ y: Int) -> Bool {
            let pixel = pixels + 4 * (y * width + x)
            return pixel[0] < 100 && pixel[1] < 100 && pixel[2] < 100 && pixel[3] == 255
        }
        func edge(_ x: Int, active: Bool) -> Bool {
            // Two-pixel stroke, four complete 6-on / 4-off cycles. The
            // starting phase depends on the system title bar height.
            let rows = (0..<height).map { yellow(x, $0) }
            guard (0..<height).allSatisfy({ y in
                guard background(x - 2, y), background(x + 1, y) else { return false }
                return rows[y] ? yellow(x - 1, y) : background(x - 1, y) && background(x, y)
            }) else { return false }
            if !active { return !rows.contains(true) }
            return (0..<10).contains { phase in
                (0..<height).allSatisfy { rows[$0] == (($0 + phase) % 10 < 6) }
            }
        }
        func patch(_ point: CGPoint, rgb: [Int], tolerance: Int) -> Bool {
            for row in (Int(point.y) - 2)...(Int(point.y) + 2) {
                for col in (Int(point.x) - 2)...(Int(point.x) + 2) {
                    guard (0..<height).contains(row), (0..<width).contains(col) else { return false }
                    let pixel = pixels + 4 * (row * width + col)
                    guard pixel[3] == 255, (0..<3).allSatisfy({ abs(Int(pixel[$0]) - rgb[$0]) <= tolerance }) else {
                        return false
                    }
                }
            }
            return true
        }
        func cyan(_ level: UInt8) -> Bool {
            for y in (height / 2 - 6)..<(height / 2 + 6) {
                for x in (rearX + 2)...(rearX + 3) {
                    let p = pixels + 4 * (y * width + x)
                    guard p[0] == 0, p[1] == level, p[2] == level, p[3] == 255 else { return false }
                }
            }
            return true
        }
        // Plain hover must never leave the multi-selection solid green
        // stroke at either crossing. The original dash check also rejects solid yellow.
        func greenRows(_ x: Int) -> Int {
            (0..<height).filter { y in
                ((x - 2)...(x + 1)).contains { col in
                    let p = pixels + 4 * (y * width + col)
                    let g = Int(p[1])
                    return g > 120 && g > Int(p[0]) + 50 && g > Int(p[2]) + 30
                }
            }.count
        }
        let frontGreen = greenRows(frontX), rearGreen = greenRows(rearX)
        let front = edge(frontX, active: target == .front)
        let rear = edge(rearX, active: target == .rear)
        let black = patch(blackPoint, rgb: [0, 0, 0], tolerance: 0)
        let blueFull = patch(bluePoint, rgb: [23, 85, 212], tolerance: 0)
        let blueDim = patch(bluePoint, rgb: [9, 34, 85], tolerance: 1)
        let cyanFull = cyan(255), cyanDim = cyan(102)
        let colors: Bool
        switch target {
        case .grid:
            // Either the entire grid is exposed or there is no candidate.
            // Neither tested window may be individually lit or outlined.
            colors = (blueFull && cyanFull) || (blueDim && cyanDim)
        case .front: colors = blueDim && cyanFull
        case .rear: colors = blueFull && cyanDim
        }
        let blueState = blueFull ? "full" : blueDim ? "dim" : "wrong"
        let cyanState = cyanFull ? "full" : cyanDim ? "dim" : "wrong"
        let frontRows = (0..<height).filter { yellow(frontX, $0) }.count
        let rearRows = (0..<height).filter { yellow(rearX, $0) }.count
        actual = "frontEdgeOK=\(front) rearEdgeOK=\(rear) yellowRows=\(frontRows),\(rearRows)"
            + " greenRows=\(frontGreen),\(rearGreen) blue5x5=\(blueState) cyan2x12=\(cyanState) blackCover5x5=\(black)"
        return front && rear && black && colors && frontGreen == 0 && rearGreen == 0
    }
}
