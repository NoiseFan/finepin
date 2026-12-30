import AppKit
import CoreMedia
import ImageIO

/// Unattached views, synthetic row IDs and a private wheel source. No windows,
/// desktop discovery, platform stream, focus changes or clipboard operations.
@main
@MainActor
struct ScrollRegionSmoke {
    // The embedded canvas needs a text board at initialization. Reject all
    // actual reads and writes, without constructing an AppKit pasteboard.
    struct ForbiddenBoard {
        func clearContents() { preconditionFailure() }
        func string(forType: NSPasteboard.PasteboardType) -> String? { preconditionFailure() }
        func setString(_ string: String, forType: NSPasteboard.PasteboardType) -> Bool { preconditionFailure() }
    }
    static let forbiddenBoard = ForbiddenBoard()
    static let screen = CGRect(x: 0, y: 0, width: 960, height: 600)
    static let region = CGRect(x: 20, y: 20, width: 120, height: 120)
    static let signature = PinDisplaySignature(id: 42, frame: screen, scale: 2,
                                              pixels: CGSize(width: 1920, height: 1200), rotation: 0, mode: 1)
    static let inside = CGPoint(x: 64, y: 64)

    static func page(_ offset: Int = 0, width: Int = 240, height: Int = 240) -> CGImage {
        let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let words = c.data!.assumingMemoryBound(to: UInt32.self)
        for y in 0..<height {
            let tint = UInt32(offset + y) &* 2_654_435_761
            (words + y * width).initialize(repeating: 0xff000000 | tint, count: width)
        }
        return c.makeImage()!
    }

    static func key(_ code: UInt16, command: Bool = false, repeating: Bool = false, characters: String = "") -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: command ? .command : [],
                         timestamp: 0, windowNumber: 0, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters,
                         isARepeat: repeating, keyCode: code)!
    }

    static func wheel(at point: CGPoint) -> NSEvent {
        let source = CGEventSource(stateID: .privateState)!
        let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1,
                            wheel1: -13, wheel2: 0, wheel3: 0)!
        event.location = point
        return NSEvent(cgEvent: event)!
    }

    static func awaitCondition(_ description: String, _ test: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !test() {
            precondition(ContinuousClock.now < deadline, description)
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    actor ObservedMatcher: ScrollCaptureSessionMatching {
        private let stitcher = ScrollStitcher()
        private(set) var rejections = 0

        func match(_ image: CGImage, against previous: ScrollStitchSnapshot?) async -> ScrollStitchResult {
            let result = await stitcher.match(image, against: previous)
            if case .rejected = result { rejections += 1 }
            return result
        }
    }

    @MainActor
    final class Harness: ScrollStreamDriver {
        let view: SelectionOverlayView
        let directory: URL
        var run: ScrollRegionCapture?
        var session: ScrollCaptureSession?
        var feed: ScrollStreamFeed?
        var tick: (() -> Void)?
        var trusted = true
        var mode = ScrollMode.manual
        var matcher: any ScrollCaptureSessionMatching = ScrollStitcher()
        var encoder: ScrollRegionEnvironment.Encode?
        var checks: [String] = []
        var posts: [CGPoint] = []
        var events: [ScrollRegionCapture.Event] = []
        var starts = 0
        var stops = 0
        var targetPresent = true
        var position: ScrollWheelPosition?
        var milliseconds: Int64?
        var mark: UInt64 {
            guard let milliseconds else { return ScrollStreamObservation.mark() }
            return CMClockConvertHostTimeToSystemUnits(CMTime(value: milliseconds, timescale: 1000))
        }

        func advance(_ ticks: Int) async throws {
            for _ in 0..<ticks {
                milliseconds! += 17
                tick?()
                feed?.idle(at: mark)
                try await Task.sleep(for: .milliseconds(1))
            }
            layout()
        }

        var notice: String? {
            let panel = run!.preview.subviews.first { $0 !== run!.preview.toolbar }
            guard let panel, !panel.isHidden else { return nil }
            return panel.subviews.compactMap { $0 as? NSTextField }.first?.stringValue
        }

        init(_ directory: URL, scrollable: Bool = true, snapshot: CGImage? = nil,
             onOutput: @escaping (ShotToolbarOutput) -> Void = { _ in preconditionFailure() }) {
            self.directory = directory
            view = SelectionOverlayView(image: snapshot ?? page(width: 1920, height: 1200), displayID: 42,
                                        onPointerDown: { _, _ in preconditionFailure() },
                                        onPointerMove: { _ in preconditionFailure() },
                                        onPointerUp: { _, _ in preconditionFailure() },
                                        onShiftChanged: { _ in }, onZoomIn: {}, onZoomOut: {}, onCopyColor: {},
                                        onOutput: onOutput, onFullScreen: { _ in },
                                        onRestore: { _ in }, onCancel: { preconditionFailure() })
            view.frame = screen
            view.pixelScale = 2
            view.showsWaitingHint = false
            view.setMagnifierVisible(false)
            if scrollable { view.onScroll = { [weak self] in self?.begin() } }
            select(region)
        }

        func select(_ rect: CGRect) {
            view.selection = rect
            view.selectedPixels = SelectionSize.pixels(for: rect, in: screen, image: signature.pixels)
            view.showsRegionToolbar = true
            layout()
        }

        func layout() {
            precondition(view.window == nil)
            view.layout()
            run?.preview.toolbar.layout()
        }

        var size: SelectionSizeControl { view.subviews.compactMap { $0 as? SelectionSizeControl }.first! }
        var primary: ShotToolbar { view.subviews.compactMap { $0 as? ShotToolbar }.first! }
        var entry: NSButton? { primary.subviews.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "scroll" } }
        var failure: String? { view.subviews.compactMap { $0 as? NSTextField }.first?.stringValue }
        var buttons: [NSButton] { run!.preview.toolbar.subviews.compactMap { $0 as? NSButton } }

        func start() async throws { starts += 1 }
        func stop() async throws { stops += 1 }

        func begin() {
            var environment = ScrollRegionEnvironment(hasAccess: { [unowned self] in
                checks.append("access")
                return trusted
            }, mode: { [unowned self] in
                checks.append("mode")
                return mode
            }, makeSession: { [unowned self] source, mode in
                checks.append("adapters")
                if view.selection == region {
                    precondition(source.selection == CGRect(x: 40, y: 920, width: 240, height: 240))
                } else {
                    precondition(source.selection == view.selectedPixels)
                }
                let stream = ScrollStream(source: source, current: { signature }) { [unowned self] _, feed in
                    self.feed = feed
                    return self
                }
                let wheel = ScrollWheel(source: source, displayBounds: screen, resolve: { [unowned self] _ in
                    targetPresent ? ScrollWheelTarget(pid: 1, windowID: 1) : nil
                }, post: { [unowned self] _, point, _ in
                    posts.append(point)
                    return true
                }, read: { [unowned self] _, _ in position })!
                let clock = ScrollCaptureSessionClock(now: { [unowned self] in ScrollStreamObservation.time(at: mark) },
                                                      schedule: { [unowned self] in tick = $0; return nil })
                session = ScrollCaptureSession(source: source, mode: mode, stream: stream, wheel: wheel,
                                               clock: clock, matcher: matcher)
                return session
            })
            if let encoder { environment.encode = encoder }
            run = ScrollRegionCapture(view: view, signature: signature, environment: environment, directory: directory) {
                [unowned self] _, event in events.append(event)
            }
            run?.start()
            layout()
        }

        func ready() async throws {
            try await awaitCondition("stream start") { starts == 1 }
            feed!.complete(page(), at: mark)
            try await awaitCondition("first frame") { session?.state.canOutput == true }
            layout()
        }

        func checkFrozenInput() {
            for point in [region.origin, inside, CGPoint(x: region.maxX, y: region.maxY)] {
                func mouse(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                view.mouseDown(with: mouse(.leftMouseDown))
                view.mouseDragged(with: mouse(.leftMouseDragged))
                view.mouseUp(with: mouse(.leftMouseUp))
                view.mouseMoved(with: mouse(.mouseMoved))
                precondition(!view.adjustingSelection && view.selection == region)
            }
            size.toggleLock()
            precondition(size.state.handles.isEmpty && size.state.frozenPoints == region.size)
        }

        func checkSurface() {
            let width = Int(screen.width)
            let height = Int(screen.height)
            let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            precondition(view.window == nil && view.scrollCapture != nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            view.draw(screen)
            NSGraphicsContext.restoreGraphicsState()
            func alpha(_ x: Int, _ y: Int) -> UInt8 {
                context.data!.load(fromByteOffset: ((height - 1 - y) * width + x) * 4 + 3, as: UInt8.self)
            }
            // No frozen bitmap in the live area. Keep a hit-testable film and
            // a visible stroke but no handles outside the four corners.
            precondition((1...4).contains(alpha(80, 80)) && (43...48).contains(alpha(600, 380)))
            // A centered one-point stroke covers half of each adjacent
            // pixel at 1x. Sample within all four arms to reject handles.
            for y in [25, 70, 135] {
                for (inner, outer) in [(20, 19), (139, 140)] {
                    precondition((125...132).contains(alpha(inner, y)))
                    precondition((147...154).contains(alpha(outer, y)))
                    precondition((1...4).contains(alpha(inner == 20 ? 21 : 138, y)))
                    precondition((43...48).contains(alpha(outer == 19 ? 18 : 141, y)))
                }
            }
        }

        func assertLayout() {
            let preview = run!.preview
            for frame in preview.occupiedFrames {
                precondition(screen.contains(frame) && !size.frame.intersects(frame), "\(frame) vs \(size.frame)")
            }
            precondition(!size.isHidden && size.isDisabled && size.state.frozenPoints == region.size)
            precondition(size.state.handles.isEmpty && primary.isHidden && view.selection == region)
            precondition(preview.toolbar.frame.minY == region.maxY + 8)
        }
    }

    static func checkEntry(_ directory: URL) async throws {
        let fixed = Harness(directory, scrollable: false)
        precondition(fixed.entry == nil && !fixed.view.handleScrollKey(key(1)))
        let h = Harness(directory)
        h.select(screen)
        precondition(h.entry!.isHidden && !h.view.handleScrollKey(key(1)))
        h.select(region)
        h.view.previewImage = page()
        precondition(h.entry!.isHidden && !h.view.handleScrollKey(key(1)))
        h.view.previewImage = nil
        let chinese = CommandLine.arguments.last == "(zh-Hans)"
        precondition(!h.entry!.isHidden && h.entry!.toolTip == (chinese ? "滚动截图（S）" : "Scrolling capture (S)"))
        precondition(!h.view.handleScrollKey(key(1, command: true)))
        h.select(CGRect(x: 10, y: 10, width: 15, height: 16))
        h.trusted = false
        h.entry!.performClick(nil)
        precondition(h.checks == ["access"] && h.failure == String(localized: "scroll.permission", table: "ScrollCapture"))
        h.trusted = true
        h.view.keyDown(with: key(1))
        precondition(h.checks == ["access", "access"] && h.failure == String(localized: "scroll.minimum", table: "ScrollCapture"))
        h.select(region)
        h.size.toggleLock()
        let lock = h.size.state.lockedSize
        precondition(lock == CGSize(width: 120, height: 120))
        precondition(h.view.selectedPixels?.size == CGSize(width: 240, height: 240))
        h.entry!.performClick(nil)
        precondition(h.checks.suffix(3) == ["access", "mode", "adapters"])
        h.assertLayout()
        h.checkFrozenInput()
        h.checkSurface()
        precondition(h.buttons.map(\.isEnabled) == [true, false, false, false, false])
        precondition(h.run!.beginMenu(at: inside) == nil)
        h.view.keyDown(with: key(49))
        h.view.keyDown(with: key(36))
        h.view.keyDown(with: key(1))
        h.view.scrollWheel(with: wheel(at: CGPoint(x: 80, y: 520)))
        precondition(h.posts.isEmpty && h.events.isEmpty && h.session?.state.phase == .preparing)
        try await awaitCondition("start") { h.starts == 1 }
        h.feed!.finish()
        try await awaitCondition("startup failure") { h.events.count == 1 }
        guard case .restore = h.events[0] else { preconditionFailure() }
        precondition(h.size.state.lockedSize == lock && !h.size.isDisabled && h.view.selection == region)
        precondition(h.view.scrollCapture == nil && h.view.canStartScroll && !h.primary.isHidden)
        precondition(h.failure == String(localized: "scroll.startFailed", table: "ScrollCapture"))
        print("PASS entry scope, preflight order, preparation, joint placement and ratio restoration")
    }

    static func checkInput(_ directory: URL) async throws {
        let h = Harness(directory)
        h.view.keyDown(with: key(1))
        try await h.ready()
        h.assertLayout()
        h.checkSurface()
        let run = h.run!
        let session = h.session!
        let image = run.preview.image!
        precondition(h.buttons.allSatisfy(\.isEnabled))
        precondition(!h.view.handleScrollKey(key(12, command: true)))
        precondition(!h.view.performKeyEquivalent(with: key(12, command: true)))
        precondition(!h.view.handleScrollKey(key(18, command: true, characters: "q")))
        precondition(h.view.handleScrollKey(key(1)) && h.checks.count == 3)
        h.view.scrollWheel(with: wheel(at: .zero))
        let point = CGPoint(x: 80, y: 520)
        h.view.scrollWheel(with: wheel(at: point))
        precondition(h.posts == [point])
        h.view.keyDown(with: key(49))
        h.view.keyDown(with: key(49, repeating: true))
        h.view.scrollWheel(with: wheel(at: point))
        precondition(h.posts == [point] && session.state.mode == .automatic)
        precondition(run.beginMenu(at: .zero) == nil)
        let menu = run.beginMenu(at: inside)!
        let chinese = CommandLine.arguments.last == "(zh-Hans)"
        precondition(menu.items.map(\.title) == (chinese ? ["手动滚动", "自动滚动"] : ["Manual scrolling", "Automatic scrolling"]))
        precondition(menu.items.map(\.state) == [.off, .on] && menu.items.allSatisfy(\.isEnabled))
        h.tick?()
        run.lostFocus()
        h.view.keyDown(with: key(53))
        run.endMenu()
        precondition(h.posts == [point] && session.state.mode == .automatic && h.events.isEmpty)
        let next = run.beginMenu(at: inside)!
        next.performActionForItem(at: 0)
        run.endMenu()
        precondition(session.state.mode == .manual)
        h.buttons[2].performClick(nil)
        precondition(session.state.mode == .automatic)
        h.targetPresent = false
        h.tick?()
        h.layout()
        precondition(session.state.mode == .manual && run.preview.image === image)
        h.assertLayout()
        h.targetPresent = true
        h.view.scrollWheel(with: wheel(at: point))
        h.feed!.complete(page(500), at: ScrollStreamObservation.mark())
        try await awaitCondition("pause") { session.state.needsRollback }
        h.layout()
        precondition(!h.buttons[2].isEnabled && h.buttons[4].isEnabled)
        let paused = run.beginMenu(at: inside)!
        precondition(paused.items.map(\.isEnabled) == [true, false])
        run.endMenu()
        h.feed!.complete(page(), at: ScrollStreamObservation.mark())
        try await awaitCondition("rollback") { !session.state.needsRollback }
        h.feed!.complete(page(48), at: ScrollStreamObservation.mark())
        try await awaitCondition("append") { session.state.pixelSize?.height == 288 }
        h.layout()
        h.assertLayout()
        h.feed!.finish()
        try await awaitCondition("interruption") { session.state.phase == .stopped(.interrupted) }
        h.layout()
        precondition(run.beginMenu(at: inside) == nil && !h.buttons[2].isEnabled)
        h.view.keyDown(with: key(36))
        h.view.keyDown(with: key(36))
        h.layout()
        precondition(h.buttons.map(\.isEnabled) == [true, false, false, false, false])
        try await awaitCondition("copy") { !h.events.isEmpty }
        guard h.events.count == 1, case .copy(let png) = h.events[0] else { preconditionFailure() }
        let output = CGImage(pngDataProviderSource: CGDataProvider(data: png as CFData)!, decode: nil,
                             shouldInterpolate: false, intent: .defaultIntent)!
        precondition(output.width == 240 && output.height == 288)
        precondition(ScrollStitchSnapshot.maximumHeight(forWidth: 1_920) == 20_833)
        precondition(ScrollStitchSnapshot.maximumHeight(forWidth: 960) == 24_000)
        precondition(output.dataProvider!.data! as Data == page(height: 288).dataProvider!.data! as Data)
        run.stop()
        print("PASS wheel routing, menu, target loss, pause/rollback, interruption and one pixel-exact in-memory PNG")
    }

    static func checkAutomatic(_ directory: URL) async throws {
        let h = Harness(directory)
        h.mode = .automatic
        h.milliseconds = 1_000
        h.view.keyDown(with: key(1))
        try await h.ready()
        try await h.advance(120)
        let delivered = h.posts.count
        precondition(delivered > 0 && h.session?.state.mode == .automatic)
        precondition(h.run!.beginMenu(at: inside) != nil)
        h.milliseconds! += 4_000
        try await h.advance(1)
        precondition(h.posts.count == delivered && h.session?.state.mode == .automatic)
        h.run!.endMenu()
        try await h.advance(165)
        precondition(h.posts.count > delivered && h.session?.state.mode == .automatic)
        try await h.advance(100)
        precondition(h.session?.state.mode == .manual && h.mode == .automatic)
        precondition(h.notice == String(localized: "scroll.stalled", table: "ScrollCapture"))
        let stopped = h.posts.count
        try await h.advance(10)
        precondition(h.posts.count == stopped)
        h.view.scrollWheel(with: wheel(at: CGPoint(x: 80, y: 520)))
        precondition(h.posts.count == stopped + 1)
        h.view.keyDown(with: key(49))
        precondition(h.session?.state.mode == .automatic)
        h.run!.cancel()

        let bottom = Harness(directory)
        bottom.position = ScrollWheelPosition(value: 10, maximum: 10)
        bottom.mode = .automatic
        bottom.milliseconds = 2_000
        bottom.view.keyDown(with: key(1))
        try await bottom.ready()
        try await bottom.advance(30)
        precondition(bottom.session?.state.phase == .stopped(.bottom) && bottom.posts.isEmpty)
        precondition(!bottom.buttons[2].isEnabled && bottom.buttons[4].isEnabled)
        precondition(bottom.run!.beginMenu(at: inside) == nil)
        bottom.run!.cancel()
        print("PASS simulated 4 s menu, 3 s stall reset, manual recovery, automatic reentry and bottom stop")
    }

    static func checkTargetLossDuringRetry(_ directory: URL) async throws {
        let h = Harness(directory)
        let matcher = ObservedMatcher()
        h.matcher = matcher
        h.mode = .automatic
        h.milliseconds = 1_000
        h.view.keyDown(with: key(1))
        try await h.ready()
        let image = h.run!.preview.image!
        let unmatched = page(500)
        // Starting the second match proves that the first rejection put the
        // policy in retry mode. Do not wait on a guessed matcher latency.
        for _ in 0..<40 {
            h.milliseconds! += 70
            h.tick?()
            h.feed!.complete(unmatched, at: h.mark)
            try await Task.sleep(for: .milliseconds(4))
            if await matcher.rejections >= 2 { break }
        }
        let failures = await matcher.rejections
        precondition(failures == 2 && h.session?.state.mode == .automatic)
        h.targetPresent = false
        h.tick?()
        h.layout()
        precondition(h.notice == String(localized: "scroll.targetLeft", table: "ScrollCapture"))
        precondition(h.session?.state.needsRollback == true && h.session?.state.canToggle == false)
        guard !h.buttons[2].isEnabled else {
            print("FAIL target lost during automatic retry: canToggle=false button.isEnabled=true")
            exit(2)
        }
        precondition(h.buttons[4].isEnabled && h.run!.preview.image === image)
        h.buttons[2].performClick(nil)
        h.view.keyDown(with: key(49))
        precondition(h.session?.state.mode == .manual)
        let menu = h.run!.beginMenu(at: inside)!
        precondition(menu.items.map(\.isEnabled) == [true, false])
        h.run!.endMenu()
        h.layout()
        precondition(!h.buttons[2].isEnabled && h.notice == String(localized: "scroll.paused", table: "ScrollCapture"))
        h.targetPresent = true
        h.view.scrollWheel(with: wheel(at: CGPoint(x: 80, y: 520)))
        h.milliseconds! += 70
        h.feed!.complete(page(), at: h.mark)
        try await awaitCondition("target rollback") { h.session?.state.needsRollback == false }
        h.layout()
        precondition(h.buttons[2].isEnabled && h.notice == nil)
        h.buttons[2].performClick(nil)
        precondition(h.session?.state.mode == .automatic)
        h.run!.cancel()
        print("PASS target loss during retry disables mode switching until rollback")
    }

    static func checkOutput(_ directory: URL) async throws {
        let h = Harness(directory)
        h.mode = .automatic
        h.view.keyDown(with: key(1))
        try await h.ready()
        precondition(h.session?.state.mode == .automatic)
        h.buttons[3].performClick(nil)
        try await awaitCondition("save") { !h.events.isEmpty }
        guard h.events.count == 1, case .saved = h.events[0] else { preconditionFailure() }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        precondition(files.count == 1 && files[0].pathExtension == "png")
        let png = try Data(contentsOf: files[0])
        precondition(png == page().screenshotPNG())
        h.run?.stop()
        let editor = Harness(directory)
        editor.entry!.performClick(nil)
        try await editor.ready()
        editor.buttons[1].performClick(nil)
        try await awaitCondition("editor") { !editor.events.isEmpty }
        guard case .editor(let image) = editor.events[0] else { preconditionFailure() }
        precondition(image.width == 240 && image.height == 240)
        editor.run?.outputFailed()
        editor.layout()
        precondition(editor.buttons[4].isEnabled && !editor.buttons[2].isEnabled)
        editor.buttons[4].performClick(nil)
        try await awaitCondition("retry copy") { editor.events.count == 2 }
        guard case .copy(let copy) = editor.events[1] else { preconditionFailure() }
        precondition(copy == png)
        editor.run?.stop()
        for stage in 0...3 {
            let c = Harness(directory)
            c.view.keyDown(with: key(1))
            if stage > 0 { try await c.ready() }
            if stage == 1 { c.buttons[3].performClick(nil) }
            if stage == 2 { c.run!.lostFocus() }
            else if stage == 3 { c.buttons[0].performClick(nil) }
            else { c.view.keyDown(with: key(53)) }
            c.feed?.complete(page(48), at: ScrollStreamObservation.mark())
            c.tick?()
            try await Task.sleep(for: .milliseconds(10))
            precondition(c.events.count == 1)
            switch c.events[0] {
            case .focusLost where stage == 2, .cancel where stage != 2: break
            default: preconditionFailure()
            }
            precondition(c.posts.isEmpty && c.view.scrollCapture == nil && c.feed?.finished != false)
        }
        let remaining = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        precondition(files == remaining)
        let date = Date(timeIntervalSince1970: 0)
        let name = directory.appendingPathComponent(ScreenshotFile.filename(at: date))
        try Data([42]).write(to: name, options: .withoutOverwriting)
        guard case .file(let temporary) = await ScrollRegionPNG.encode(page(), savingIn: directory) else { preconditionFailure() }
        precondition(ScrollRegionPNG.publish(temporary, in: directory, at: date))
        let original = try Data(contentsOf: name)
        let second = try Data(contentsOf: directory.appendingPathComponent(name.deletingPathExtension().lastPathComponent + "-2.png"))
        precondition(original == Data([42]) && second == png)
        print("PASS save, editor payload, retry, Escape, cancel button, focus loss and late callbacks")
    }

    @MainActor
    final class MemoryBoard: ScrollPNGDestination {
        typealias Item = [String: Data]
        enum Failure { case staging, snapshot, externalDuringRead, externalAfterClaim, write, externalAfterWrite, restore }
        static let seed: [Item] = [["plain": Data([1]), "rich": Data([2, 3])], ["url": Data([4])]]
        static let external: [Item] = [["foreign": Data([5])]]
        var changeCount = 1
        var items = seed
        var claims = 0
        var writes = 0
        var failure: Failure?
        var onRead: (() -> Void)?

        func prepare(_ png: Data) -> Item? { failure == .staging ? nil : ["png": png] }

        func snapshot() -> [Item]? {
            let old = items
            onRead?()
            if failure == .externalDuringRead { replaceExternally() }
            return failure == .snapshot ? nil : old
        }

        func claim() -> Int {
            claims += 1
            items.removeAll()
            changeCount += 1
            let version = changeCount
            if failure == .externalAfterClaim { replaceExternally() }
            return version
        }

        func replaceExternally() {
            changeCount += 1
            items = Self.external
        }

        func write(_ values: [Item]) -> Bool {
            writes += 1
            if failure == .restore { return false }
            if values.first?["png"] != nil {
                if failure == .externalAfterWrite { replaceExternally(); return false }
                if failure == .write { return false }
            }
            items = values
            return true
        }
    }

    static func checkCopyFailure(_ directory: URL) async throws {
        let h = Harness(directory)
        h.view.keyDown(with: key(1))
        try await h.ready()
        h.view.keyDown(with: key(36))
        try await awaitCondition("encoded copy") { !h.events.isEmpty }
        guard case .copy(let png) = h.events[0] else { preconditionFailure() }
        let b = MemoryBoard()
        b.failure = .write
        precondition(!h.run!.copy(png, to: b, whileActive: { true }))
        h.layout()
        precondition(h.buttons[4].isEnabled && h.run?.preview.image != nil)
        h.view.keyDown(with: key(53))
        guard b.items == MemoryBoard.seed && b.claims == 1 && b.writes == 2 else {
            print("FAIL copy rejected and Escape lost previously stored items")
            exit(3)
        }

        func attempt(_ fault: MemoryBoard.Failure?, _ expected: ScrollCopyResult,
                     _ items: [MemoryBoard.Item], claims: Int, writes: Int) {
            let destination = MemoryBoard()
            destination.failure = fault
            let outcome = destination.replace(with: png, whileActive: { true })
            precondition(outcome == expected && destination.items == items)
            precondition(destination.claims == claims && destination.writes == writes)
        }
        attempt(.staging, .failed, MemoryBoard.seed, claims: 0, writes: 0)
        attempt(.snapshot, .failed, MemoryBoard.seed, claims: 0, writes: 0)
        attempt(.externalDuringRead, .failed, MemoryBoard.external, claims: 0, writes: 0)
        attempt(.externalAfterClaim, .failed, MemoryBoard.external, claims: 1, writes: 0)
        attempt(.externalAfterWrite, .failed, MemoryBoard.external, claims: 1, writes: 1)
        attempt(.restore, .restoreFailed, [], claims: 1, writes: 2)
        attempt(nil, .delivered, [["png": png]], claims: 1, writes: 1)
        let deferred = MemoryBoard()
        var active = true
        deferred.onRead = { active = false }
        precondition(deferred.replace(with: png, whileActive: { active }) == .failed)
        precondition(deferred.claims == 0 && deferred.items == MemoryBoard.seed)
        let retry = Harness(directory)
        let board = MemoryBoard()
        retry.view.keyDown(with: key(1))
        try await retry.ready()
        retry.buttons[4].performClick(nil)
        try await awaitCondition("copy before retry") { retry.events.count == 1 }
        guard case .copy(let first) = retry.events[0] else { preconditionFailure() }
        board.failure = .write
        precondition(!retry.run!.copy(first, to: board, whileActive: { true }))
        precondition(board.items == MemoryBoard.seed)
        board.failure = nil
        retry.view.keyDown(with: key(36))
        retry.view.keyDown(with: key(36))
        try await awaitCondition("copy retry") { retry.events.count == 2 }
        guard case .copy(let second) = retry.events[1] else { preconditionFailure() }
        precondition(first == second && retry.run!.copy(second, to: board, whileActive: { true }))
        precondition(board.items == [["png": first]] && board.claims == 2 && board.writes == 3)
        retry.run!.stop()
        print("PASS in-memory rejection, Escape, restore, concurrent writes, failed recovery and a single retry")
    }

    static func checkEncodingCancellation(_ directory: URL) async throws {
        let h = Harness(directory)
        var file: URL?
        var resume: CheckedContinuation<Void, Never>?
        h.encoder = { image, destination in
            let result = await ScrollRegionPNG.encode(image, savingIn: destination)
            guard case .file(let temporary) = result else { preconditionFailure() }
            file = temporary
            await withCheckedContinuation { resume = $0 }
            return result
        }
        h.view.keyDown(with: key(1))
        try await h.ready()
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        h.buttons[3].performClick(nil)
        try await awaitCondition("staged save") { resume != nil }
        let temporary = file!
        h.layout()
        precondition(FileManager.default.fileExists(atPath: temporary.path))
        precondition(h.run!.preview.image != nil && h.buttons.map(\.isEnabled) == [true, false, false, false, false])
        h.view.keyDown(with: key(36))
        h.view.keyDown(with: key(53))
        resume?.resume()
        try await awaitCondition("staged PNG discarded") { !FileManager.default.fileExists(atPath: temporary.path) }
        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        guard remaining == files, h.events.count == 1, case .cancel = h.events[0] else { preconditionFailure() }
        print("PASS cancellation after PNG staging leaves existing outputs unchanged")
    }

    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try checkSelectionOutline(directory)
        try await checkPointEditing(directory)
        try await checkEntry(directory)
        try await checkInput(directory)
        try await checkAutomatic(directory)
        try await checkTargetLossDuringRetry(directory)
        try await checkOutput(directory)
        try await checkEncodingCancellation(directory)
        try await checkCopyFailure(directory)
        if CommandLine.arguments.last == "(en)" {
            try await renderAlbum(in: URL(fileURLWithPath: CommandLine.arguments[2]), scratch: directory)
        }
    }
}
