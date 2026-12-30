import CoreGraphics
import CoreMedia
import Foundation
import Testing
@testable import FinepinCore

/// The only producer is an in-memory page of numbered rows. The real stream,
/// wheel, policy and stitcher run against synthetic adapters and a manual clock.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ScrollCaptureSessionTests {
    @MainActor
    final class Matcher: ScrollCaptureSessionMatching {
        let stitcher = ScrollStitcher()
        var matches = 0
        var afterMatch: (() async throws -> Void)?
        var compared: CheckedContinuation<Void, Never>?
        var delayComparison = false
        var comparisonDelay = Duration.zero
        var comparisons = 0
        var delayMatch = false
        var held: CheckedContinuation<Void, Never>?

        func compare(_ lhs: CGImage, _ rhs: CGImage) async -> Bool {
            comparisons += 1
            let equal = await ScrollCaptureSession.identical(lhs, rhs)
            if comparisonDelay > .zero { try? await Task.sleep(for: comparisonDelay) }
            if delayComparison {
                delayComparison = false
                await withCheckedContinuation { compared = $0 }
            }
            return equal
        }

        func match(_ image: CGImage, against previous: ScrollStitchSnapshot?) async -> ScrollStitchResult {
            let result = await stitcher.match(image, against: previous)
            if delayMatch {
                delayMatch = false
                await withCheckedContinuation { held = $0 }
            }
            matches += 1
            if let afterMatch {
                do { try await afterMatch() } catch {
                    if !Task.isCancelled { Issue.record(error) }
                }
            }
            return result
        }
    }

    @MainActor
    final class Rig: ScrollStreamDriver {
        let matcher = Matcher()
        var session: ScrollCaptureSession!
        var feed: ScrollStreamFeed!
        var current: PinDisplaySignature?
        var target: ScrollWheelTarget? = .init(pid: 7, windowID: 90)
        var position: ScrollWheelPosition?
        var tick: (() -> Void)?
        var ms = 1_000
        var reads = 0
        var checks = 0
        var posts: [ScrollWheelDelta] = []
        var stops = 0
        var notices: [ScrollPolicy.Notice] = []
        var states: [ScrollCaptureSession.State] = []
        var outputs: [(ScrollPolicy.Output, CGImage?)] = []
        var delayRead = false
        var reading: CheckedContinuation<Void, Never>?
        var failPost = false

        var time: UInt64 {
            CMClockConvertHostTimeToSystemUnits(CMTime(value: Int64(ms), timescale: 1_000))
        }

        var distance: Int { posts.reduce(0) { $0 - Int($1.pixels) } }

        init(_ mode: ScrollMode = .automatic, scale: Int = 1, height: Int = 144, liveClock: Bool = false) throws {
            let pixels = CGSize(width: 64, height: height)
            let bounds = CGRect(x: 0, y: 0, width: 64 / scale, height: height / scale)
            current = PinDisplaySignature(id: 9, frame: bounds, scale: CGFloat(scale),
                                          pixels: pixels, rotation: 0, mode: 1)
            let source = try #require(PinSource(displayID: 9, displaySize: bounds.size, imageSize: pixels,
                                                selection: CGRect(origin: .zero, size: pixels), signature: current))
            let stream = ScrollStream(source: source, current: { [weak self] in
                self?.checks += 1
                return self?.current
            }, connect: { [weak self] _, feed in
                guard let self else { throw CancellationError() }
                self.feed = feed
                return self
            })
            let adapter = ScrollWheel(
                source: source, displayBounds: bounds,
                resolve: { [weak self] _ in self?.target },
                post: { [weak self] target, point, delta in
                    guard let self, !failPost else { return false }
                    #expect(target == self.target)
                    if delta.lines == nil {
                        #expect(point == CGPoint(x: bounds.midX, y: bounds.midY))
                        #expect(delta.phase == 0 && delta.momentum == 0)
                    }
                    posts.append(delta)
                    return true
                }, read: { [weak self] _, _ in
                    guard let self else { return nil }
                    reads += 1
                    if delayRead {
                        delayRead = false
                        await withCheckedContinuation { reading = $0 }
                    }
                    return position
                })
            let clock = ScrollCaptureSessionClock(now: { [weak self] in
                ScrollStreamObservation.time(at: self?.time ?? 0)
            }, schedule: { [weak self] tick in
                self?.tick = tick
                return nil
            })
            session = ScrollCaptureSession(source: source, mode: mode, stream: stream, wheel: try #require(adapter),
                                           clock: liveClock ? .live : clock, matcher: matcher, previewBound: 96,
                                           samePixels: matcher.compare)
            session.onEvent = { [weak self] _, event in
                switch event {
                case .changed(let state, let notice):
                    self?.states.append(state)
                    if let notice { self?.notices.append(notice) }
                case .output(let action, let image): self?.outputs.append((action, image))
                }
            }
        }

        func start() async throws {}
        func stop() async throws { stops += 1 }

        func release() {
            matcher.compared?.resume()
            matcher.compared = nil
            matcher.held?.resume()
            matcher.held = nil
            reading?.resume()
            reading = nil
        }

        func begin(_ first: CGImage? = nil) async throws {
            session.start()
            try await wait { self.feed != nil }
            if let first {
                send(first)
                try await wait { self.session.preview != nil }
            }
        }

        func send(_ image: CGImage, after delay: Int = 70) {
            ms += delay
            feed.complete(image, at: time)
        }

        func idle(after delay: Int = 70) {
            ms += delay
            feed.idle(at: time)
        }

        func advance(_ delay: Int = 17) {
            ms += delay
            tick?()
        }

        func batch(points: Int = 21) async throws {
            let start = distance
            for _ in 0..<40 where distance - start < points {
                advance()
                await Task.yield()
            }
            try #require(distance - start == points)
        }

        func manual(x: CGFloat = 16) -> ScrollWheel.Result {
            let delta = ScrollWheelDelta(continuous: false, pixels: -10, lines: -1, fixed: -1, phase: 0, momentum: 0)!
            return session.forwardManual(at: CGPoint(x: x, y: 24), delta: delta)
        }

        func wait(_ ready: () -> Bool, at location: SourceLocation = #_sourceLocation) async throws {
            let limit = ContinuousClock.now + .seconds(2)
            while !ready(), ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(1)) }
            try #require(ready(), sourceLocation: location)
        }
    }

    func page(offset: Int = 0, bar: Int = 0, height: Int = 144, alternate: Bool = false) -> CGImage {
        let layout = alternate ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast
        let context = CGContext(data: nil, width: 64, height: height, bitsPerComponent: 8, bytesPerRow: 256,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: layout.rawValue)!
        let pixels = context.data!.assumingMemoryBound(to: UInt32.self)
        for y in 0..<height {
            let value: UInt32
            if y < bar { value = 0xFF00AA00 + UInt32(y) }
            else if y >= height - bar { value = 0xFF00BB00 + UInt32(height - y) }
            else { value = 0xFFAA0000 + UInt32(offset + y - bar) }
            (pixels + y * 64).initialize(repeating: value, count: 64)
        }
        return context.makeImage()!
    }

    func verifyOutput(_ rig: Rig, _ action: ScrollPolicy.Output, expected: CGImage) async throws {
        try #require(rig.session.output(action))
        #expect(!rig.session.output(.copy))
        #expect(!rig.session.output(.editor))
        #expect(rig.session.state.phase == .generating(action))
        try await rig.wait { rig.outputs.count == 1 && rig.stops == 1 }
        #expect(rig.session.state.phase == .completed)
        #expect(rig.outputs[0].0 == action)
        let image = try #require(rig.outputs[0].1)
        #expect(image.width == expected.width && image.height == expected.height)
        let actual = try #require(ScrollStitchFrame(image))
        let reference = try #require(ScrollStitchFrame(expected))
        #expect(actual.pixels == reference.pixels)
        #expect(!rig.session.output(action))
    }

    @Test(arguments: [24, 48])
    func fixedBarsSurviveThreeAutomaticBatchesAtOneX(bar: Int) async throws {
        let rig = try Rig()
        try await rig.begin(page(bar: bar))
        #expect(rig.session.preview?.height == 96)
        for offset in [21, 42, 63] {
            try await rig.batch()
            rig.send(page(offset: offset, bar: bar))
            try await rig.wait { rig.session.state.pixelSize?.height == CGFloat(144 + offset) }
        }
        #expect(rig.distance == 63)
        #expect(rig.states.count == 5)
        try await verifyOutput(rig, .save, expected: page(bar: bar, height: 207))
    }

    @Test func retinaBatchUsesPointsAndReturnsFullResolution() async throws {
        let rig = try Rig(scale: 2, height: 288)
        try await rig.begin(page(height: 288))
        try await rig.batch()
        rig.send(page(offset: 42, height: 288))
        try await rig.wait { rig.session.state.pixelSize?.height == 330 }
        try await verifyOutput(rig, .editor, expected: page(height: 330))
    }

    @Test func firstFrameTimeoutAndStartupGates() async throws {
        for matchInFlight in [false, true] {
            let rig = try Rig()
            try await rig.begin()
            rig.idle()
            #expect(!rig.session.openMenu(insideSelection: true))
            #expect(!rig.session.output(.copy))
            rig.session.toggle()
            #expect(rig.manual() == .ignored)
            if matchInFlight {
                rig.matcher.delayMatch = true
                rig.send(page())
                try await rig.wait { rig.matcher.held != nil }
            }
            rig.advance(5_001)
            rig.release()
            rig.send(page())
            try await rig.wait { rig.stops == 1 }
            #expect(rig.states.map(\.phase) == [.preparing, .startFailed])
            #expect(rig.posts.isEmpty && rig.session.preview == nil)
        }
    }

    @Test func silentBatchTimesOutEvenWithStaleFramesOrEarlyIdle() async throws {
        let rig = try Rig()
        try await rig.begin(page())
        try await rig.batch()
        let count = rig.posts.count
        let checks = rig.checks
        rig.feed.complete(page(offset: 21), at: rig.time - 1)
        rig.idle(after: 5)
        try await rig.wait { rig.checks >= checks + 2 }
        rig.advance(100)
        #expect(rig.session.state.phase == .capturing && rig.matcher.matches == 1)
        rig.advance(1_900)
        #expect(rig.session.state.phase == .stopped(.interrupted))
        #expect(rig.posts.count == count && rig.matcher.matches == 1)
        #expect(rig.manual() == .ignored)
        try await verifyOutput(rig, .copy, expected: page())
    }

    @Test func targetLossDuringWaitOrMatchNeverPostsToReplacement() async throws {
        for stage in 0...2 {
            let rig = try Rig()
            try await rig.begin(page())
            try await rig.batch()
            if stage > 0 {
                rig.matcher.delayMatch = true
                rig.send(page(offset: 21))
                try await rig.wait { rig.matcher.held != nil }
                rig.advance(600)
                #expect(rig.manual() == .ignored && rig.distance == 21)
            }
            rig.target = .init(pid: 8, windowID: 91)
            if stage < 2 { rig.advance() }
            rig.release()
            try await rig.wait { rig.notices == [.targetLeft] }
            rig.send(page(offset: 21))
            rig.advance()
            #expect(rig.session.state.mode == .manual && rig.distance == 21)
            try await verifyOutput(rig, .copy, expected: page())
        }
    }

    @Test func manualPauseRequiresExactRollbackAndKeepsLastPreview() async throws {
        let rig = try Rig(.manual)
        try await rig.begin(page())
        let preview = rig.session.preview
        #expect(rig.manual(x: 77) == .ignored && rig.reads == 0)
        #expect(rig.manual() == .posted)
        try await rig.wait { rig.reads > 0 }
        rig.send(page(offset: 500))
        try await rig.wait { rig.session.state.needsRollback }
        #expect(!rig.session.state.canToggle)
        #expect(rig.session.openMenu(insideSelection: true))
        #expect(!rig.session.canSelect(.automatic))
        rig.session.escape()
        rig.send(page(offset: 10))
        try await rig.wait { rig.matcher.matches == 3 }
        #expect(rig.session.preview === preview && rig.session.state.needsRollback)
        rig.send(page())
        try await rig.wait { !rig.session.state.needsRollback }
        rig.send(page(offset: 12))
        try await rig.wait { rig.session.state.pixelSize?.height == 156 }
        try await verifyOutput(rig, .editor, expected: page(height: 156))
    }
}

extension ScrollCaptureSessionTests {
    @Test func stableBottomRequiresNewReadAndLastAcceptedFrame() async throws {
        for mode in ScrollMode.allCases {
            let rig = try Rig(mode)
            rig.position = .init(value: 100, maximum: 100)
            try await rig.begin(page())
            if mode == .manual {
                #expect(rig.manual(x: -1) == .ignored && rig.reads == 0)
                #expect(rig.manual() == .posted)
            }
            try await rig.wait { rig.reads > 0 }
            rig.advance()
            try await rig.wait { rig.reads >= 2 }
            rig.send(page(offset: 8))
            try await rig.wait { rig.session.state.pixelSize?.height == 152 }
            #expect(rig.session.state.phase == .capturing)
            let reads = rig.reads
            rig.idle()
            try await rig.wait { rig.session.state.phase == .stopped(.bottom) }
            #expect(rig.reads > reads)
            #expect(rig.posts.count == (mode == .manual ? 1 : 0))
            #expect(rig.manual() == .ignored && !rig.session.openMenu(insideSelection: true))
            try await verifyOutput(rig, .copy, expected: page(height: 152))
        }
    }

    @Test func changingOrLosingTheMaximumDuringBottomMatchInvalidatesConfirmation() async throws {
        for mode in ScrollMode.allCases {
            for maximum in [200.0, nil] {
                let rig = try Rig(mode)
                rig.position = .init(value: 100, maximum: 100)
                try await rig.begin(page())
                if mode == .manual { #expect(rig.manual() == .posted) }
                try await rig.wait { rig.reads > 0 }
                rig.advance()
                try await rig.wait { rig.reads >= 2 }
                rig.send(page(offset: 12))
                try await rig.wait { rig.session.state.pixelSize?.height == 156 }
                rig.matcher.delayMatch = true
                rig.send(page(offset: 12))
                try await rig.wait { rig.matcher.held != nil }
                rig.position = .init(value: 100, maximum: maximum)
                let reads = rig.reads
                rig.release()
                try await rig.wait { rig.reads > reads }
                rig.advance()
                #expect(rig.session.state.phase == .capturing)
                if mode == .automatic { #expect(rig.distance > 0) }
                else { #expect(rig.manual() == .posted) }
                rig.session.cancel()
            }
        }
    }

    @Test func aSlowReadCannotBlockTicksOrMultiplyAfterRapidSwitches() async throws {
        let rig = try Rig()
        rig.delayRead = true
        try await rig.begin(page())
        try await rig.wait { rig.reading != nil }
        rig.advance(151)
        #expect(rig.distance == 1)
        rig.session.toggle()
        #expect(rig.manual() == .posted)
        rig.session.toggle()
        rig.advance(200)
        #expect(rig.reads == 1)
        rig.target = nil
        rig.advance()
        #expect(rig.notices == [.targetLeft])
        rig.release()
        rig.session.cancel()
        try await rig.wait { rig.stops == 1 }
    }

    @Test func aNewIdleConfirmsTheLastCapturedImageAndRetriesRejectsInPlace() async throws {
        let rig = try Rig()
        try await rig.begin(page())
        try await rig.batch()
        // This image was captured during the batch, then confirmed stationary.
        rig.feed.complete(page(offset: 21), at: rig.time - 1)
        rig.idle()
        try await rig.wait { rig.session.state.pixelSize?.height == 165 }
        try await rig.batch()
        rig.send(page(offset: 500))
        try await rig.wait { rig.matcher.matches == 3 }
        for count in 4...6 {
            rig.advance()
            #expect(rig.distance == 42)
            rig.idle()
            try await rig.wait { rig.matcher.matches == count }
        }
        try await rig.wait { rig.session.state.needsRollback }
        #expect(rig.session.state.mode == .manual && rig.notices.isEmpty)
        try await verifyOutput(rig, .save, expected: page(height: 165))
    }

    @Test func menuClearsStallTimeAndStaticFramesNeverGrowThePreview() async throws {
        let rig = try Rig()
        try await rig.begin(page())
        let preview = rig.session.preview
        for index in 0..<3 {
            try await rig.batch()
            rig.send(page(), after: 700)
            try await rig.wait { rig.matcher.matches == index + 2 }
        }
        #expect(rig.session.openMenu(insideSelection: true))
        let distance = rig.distance
        rig.advance(4_000)
        #expect(rig.distance == distance && rig.notices.isEmpty)
        #expect(!rig.session.output(.save))
        rig.session.escape()
        #expect(!rig.session.state.menuOpen && rig.session.state.mode == .automatic)
        for index in 0..<5 {
            try await rig.batch()
            rig.send(page(), after: 700)
            try await rig.wait { rig.matcher.matches == index + 5 }
            if index < 4 { #expect(rig.notices.isEmpty) }
        }
        try await rig.wait { rig.notices == [.stalled] }
        #expect(rig.session.preview === preview && rig.session.state.mode == .manual)
        #expect(!rig.session.state.needsRollback && rig.manual() == .posted)
        rig.session.toggle()
        rig.session.toggle(isRepeat: true)
        #expect(rig.session.state.mode == .automatic)
        #expect(rig.session.openMenu(insideSelection: true))
        rig.session.closeMenu(selecting: .manual)
        #expect(rig.session.state.mode == .manual && rig.notices == [.stalled])
        try await verifyOutput(rig, .copy, expected: page())
    }

    @Test func outputInterruptionAndSourceLossDiscardAnInFlightAppend() async throws {
        for stage in 0...2 {
            let rig = try Rig()
            try await rig.begin(page())
            try await rig.batch()
            rig.matcher.delayMatch = true
            rig.send(page(offset: 21))
            try await rig.wait { rig.matcher.held != nil }
            rig.advance(2_100)
            #expect(rig.distance == 21 && rig.session.state.phase == .capturing)
            switch stage {
            case 0:
                #expect(rig.session.output(.copy))
                rig.release()
                try await rig.wait { !rig.outputs.isEmpty }
                #expect(rig.outputs.count == 1 && rig.outputs[0].1?.height == 144)
                continue
            case 1:
                rig.feed.finish()
                try await rig.wait { rig.session.state.phase == .stopped(.interrupted) }
            default:
                rig.current = nil
            }
            rig.release()
            try await rig.wait { rig.session.state.phase == .stopped(.interrupted) }
            try await verifyOutput(rig, .save, expected: page())
        }
    }

    @Test func cancellationInPreparationMatchingOrGenerationIsFinal() async throws {
        for stage in 0...2 {
            let rig = try Rig()
            try await rig.begin(stage == 0 ? nil : page())
            if stage == 1 {
                try await rig.batch()
                rig.matcher.delayMatch = true
                rig.send(page(offset: 21))
                try await rig.wait { rig.matcher.held != nil }
            }
            if stage == 2 { #expect(rig.session.output(.save)) }
            rig.session.escape()
            rig.session.cancel()
            rig.release()
            rig.send(page(offset: 12))
            rig.advance(6_000)
            rig.session.start()
            try await rig.wait { rig.stops == 1 }
            #expect(rig.session.state.phase == .cancelled && rig.outputs.isEmpty)
            #expect(rig.session.preview == nil && rig.session.state.pixelSize == nil)
            #expect(!rig.session.output(.editor))
        }
    }

    @Test func firstFrameAtHeightLimitStopsWithoutInput() async throws {
        let rig = try Rig(height: 24_000)
        try await rig.begin(page(height: 24_000))
        #expect(rig.session.state.phase == .stopped(.imageLimit))
        #expect(!rig.session.state.canToggle && rig.posts.isEmpty && rig.reads == 0)
        try await verifyOutput(rig, .copy, expected: page(height: 24_000))
    }

    @Test func continuousManualInputStillMatchesWhileAnAXReadIsBlocked() async throws {
        let rig = try Rig(.manual)
        try await rig.begin(page())
        rig.delayRead = true
        #expect(rig.manual() == .posted)
        try await rig.wait { rig.reading != nil }
        defer { rig.release() }
        for offset in [12, 24, 36] {
            #expect(rig.manual() == .posted)
            rig.send(page(offset: offset), after: 15)
            rig.advance()
            try await rig.wait { rig.session.state.pixelSize?.height == CGFloat(144 + offset) }
        }
        #expect(rig.reads == 1)
        try await verifyOutput(rig, .copy, expected: page(height: 180))
    }

    @Test func newerTailWhileMatchingStableBottomMustBeStitchedBeforeStopping() async throws {
        for mode in ScrollMode.allCases {
            let rig = try Rig(mode)
            rig.position = .init(value: 1, maximum: 1)
            try await rig.begin(page())
            if mode == .manual { #expect(rig.manual() == .posted) }
            try await rig.wait { rig.reads > 0 }
            rig.advance()
            try await rig.wait { rig.reads >= 2 }
            rig.send(page(offset: 10))
            try await rig.wait { rig.session.state.pixelSize?.height == 154 }
            rig.matcher.delayMatch = true
            rig.send(page(offset: 10))
            try await rig.wait { rig.matcher.held != nil }
            let checks = rig.checks
            rig.send(page(offset: 15), after: 5)
            try await rig.wait { rig.checks > checks }
            rig.release()
            try await rig.wait { rig.session.state.phase != .capturing || rig.session.state.pixelSize?.height == 159 }
            try #require(rig.session.state.phase == .capturing)
            rig.idle()
            try await rig.wait { rig.session.state.phase == .stopped(.bottom) }
            try await verifyOutput(rig, .copy, expected: page(height: 159))
        }
    }

    @Test func liveTimerExpiresWithoutAnySyntheticTicksOrFrames() async throws {
        let rig = try Rig(liveClock: true)
        rig.session.start(firstFrameTimeout: .milliseconds(100))
        try await rig.wait { rig.stops == 1 }
        #expect(rig.states.map(\.phase) == [.preparing, .startFailed])
        #expect(rig.posts.isEmpty && rig.session.preview == nil)
    }

    @Test func failedDeliveryFallsBackOnceAndRequiresAnExplicitRestart() async throws {
        let rig = try Rig()
        rig.failPost = true
        try await rig.begin(page())
        try await rig.wait { rig.reads > 0 }
        rig.advance()
        #expect(rig.session.state.mode == .manual && rig.notices == [.targetLeft])
        rig.failPost = false
        rig.advance(3_000)
        #expect(rig.posts.isEmpty && rig.notices == [.targetLeft])
        rig.session.toggle()
        try await rig.batch()
        try await verifyOutput(rig, .copy, expected: page())
    }

    @Test func lateMatchAfterMenuAndModeChangeCannotReplaceTheNewReference() async throws {
        let rig = try Rig()
        try await rig.begin(page())
        try await rig.batch()
        rig.matcher.delayMatch = true
        rig.send(page(offset: 21))
        try await rig.wait { rig.matcher.held != nil }
        #expect(!rig.session.openMenu(insideSelection: false))
        #expect(rig.session.openMenu(insideSelection: true))
        rig.advance(4_000)
        #expect(rig.distance == 21)
        rig.session.closeMenu(selecting: .manual)
        #expect(rig.manual() == .posted)
        rig.send(page(offset: 12))
        try await rig.wait { rig.session.state.pixelSize?.height == 156 }
        rig.release()
        try await rig.wait { rig.matcher.matches == 3 }
        try await verifyOutput(rig, .copy, expected: page(height: 156))
    }

    @Test func changingPositionKeepsIdenticalPixelsMovingBeyondStallInterval() async throws {
        let rig = try Rig()
        rig.position = .init(value: 0, maximum: 1_000)
        try await rig.begin(page())
        let preview = rig.session.preview
        for index in 1...7 {
            try await rig.batch()
            let reads = rig.reads
            rig.position = .init(value: Double(index * 21), maximum: 1_000)
            rig.advance(700)
            try await rig.wait { rig.reads > reads }
            rig.send(page())
            try await rig.wait { rig.matcher.matches == index + 1 }
        }
        #expect(rig.session.state.mode == .automatic && rig.notices.isEmpty)
        #expect(rig.session.preview === preview)
        try await verifyOutput(rig, .copy, expected: page())
    }
}

extension ScrollCaptureSessionTests {
    @Test(arguments: [0, 9])
    func lateBatchPixelsPrecedeTheNextPostWithoutAX(interim: Int) async throws {
        let rig = try Rig()
        try await rig.begin(page(bar: 48))
        try await rig.batch()
        rig.matcher.delayMatch = true
        rig.send(page(offset: interim, bar: 48))
        try await rig.wait { rig.matcher.held != nil }
        let checks = rig.checks
        rig.send(page(offset: 21, bar: 48), after: 600)
        try await rig.wait { rig.checks > checks }
        rig.release()
        try await rig.wait {
            if rig.session.state.pixelSize?.height == 165 { return true }
            rig.advance()
            return rig.distance > 21
        }
        try #require(rig.distance == 21)
        try await rig.batch()
        rig.send(page(offset: 42, bar: 48))
        try await rig.wait { rig.session.state.pixelSize?.height == 186 }
        try await verifyOutput(rig, .copy, expected: page(bar: 48, height: 186))
    }

    @Test func lateBatchPixelsCancelAnImminentStallWithoutAX() async throws {
        let rig = try Rig()
        try await rig.begin(page(bar: 48))
        for index in 1...3 {
            try await rig.batch()
            rig.send(page(bar: 48), after: 800)
            try await rig.wait { rig.matcher.matches == index + 1 }
        }
        try await rig.batch()
        rig.matcher.delayMatch = true
        rig.send(page(bar: 48), after: 800)
        try await rig.wait { rig.matcher.held != nil }
        let checks = rig.checks
        rig.send(page(offset: 21, bar: 48))
        try await rig.wait { rig.checks > checks }
        rig.release()
        try await rig.wait { rig.session.state.pixelSize?.height == 165 || !rig.notices.isEmpty }
        try #require(rig.notices.isEmpty)
        #expect(rig.session.state.mode == .automatic && rig.distance == 84)
        try await verifyOutput(rig, .save, expected: page(bar: 48, height: 165))
    }

    @Test(arguments: [false, true])
    func lateBatchAppendUsesTheNewReferenceEvenWithoutAnIdle(bottom: Bool) async throws {
        let rig = try Rig()
        try await rig.begin(page())
        try await rig.batch()
        if bottom {
            rig.position = .init(value: 100, maximum: 100)
            rig.advance()
            let reads = rig.reads
            try await rig.wait { rig.reads > reads }
        }
        rig.matcher.delayMatch = true
        rig.send(page(offset: 10))
        try await rig.wait { rig.matcher.held != nil }
        let checks = rig.checks
        rig.send(page(offset: 15), after: 5)
        try await rig.wait { rig.checks > checks }
        rig.release()
        try await rig.wait {
            if rig.session.state.pixelSize?.height == 159 { return true }
            rig.advance()
            return rig.distance > 21 || rig.session.state.phase != .capturing
        }
        try #require(rig.session.state.pixelSize?.height == 159)
        #expect(rig.states.compactMap { $0.pixelSize?.height } == [144, 154, 159])
        #expect(rig.distance == 21)
        if bottom {
            rig.advance(2_001)
            #expect(rig.session.state.phase == .stopped(.interrupted))
        }
        try await verifyOutput(rig, .save, expected: page(height: 159))
    }

    @Test(arguments: [false, true])
    func identicalObjectsCannotKeepACompletedMatchPending(bottom: Bool) async throws {
        let rig = try Rig()
        if bottom { rig.position = .init(value: 1, maximum: 1) }
        try await rig.begin(page())
        if bottom {
            try await rig.wait { rig.reads > 0 }
            rig.advance()
            try await rig.wait { rig.reads >= 2 }
            rig.send(page(offset: 10))
            try await rig.wait { rig.session.state.pixelSize?.height == 154 }
        } else {
            try await rig.batch()
        }
        let count = rig.matcher.matches
        let offset = bottom ? 10 : 0
        var previous = page(offset: offset)
        rig.matcher.afterMatch = { [weak rig] in
            guard let rig, rig.matcher.matches < count + 8 else { return }
            let next = page(offset: offset)
            #expect(previous !== next)
            previous = next
            let checks = rig.checks
            rig.send(next, after: 1)
            try await rig.wait { rig.checks > checks }
        }
        rig.send(previous)
        try await rig.wait {
            if bottom { return rig.session.state.phase == .stopped(.bottom) }
            rig.advance()
            return rig.distance > 21
        }
        #expect(rig.matcher.matches - count <= 2)
        #expect(rig.notices.isEmpty)
        try await verifyOutput(rig, .copy, expected: page(height: 144 + offset))
    }

    @Test func lateBatchChangeDuringSlowDuplicateComparisonKeepsLastPixels() async throws {
        let rig = try Rig()
        try await rig.begin(page(bar: 48))
        try await rig.batch()
        rig.matcher.delayMatch = true
        rig.matcher.delayComparison = true
        rig.send(page(bar: 48))
        try await rig.wait { rig.matcher.held != nil }
        var checks = rig.checks
        rig.send(page(bar: 48), after: 10)
        try await rig.wait { rig.checks > checks }
        rig.release()
        try await rig.wait { rig.matcher.compared != nil }
        // A second full buffer matches too. Deliver the actual movement
        // while the duplicate check on that second buffer is suspended.
        checks = rig.checks
        rig.send(page(bar: 48), after: 20)
        try await rig.wait { rig.checks > checks }
        rig.matcher.delayComparison = true
        rig.release()
        try await rig.wait { rig.matcher.compared != nil }
        for offset in [10, 21] {
            checks = rig.checks
            rig.send(page(offset: offset, bar: 48), after: 50)
            try await rig.wait { rig.checks > checks }
            rig.advance()
            #expect(rig.distance == 21)
        }
        rig.release()
        try await rig.wait { rig.session.state.pixelSize?.height == 165 }
        try await verifyOutput(rig, .copy, expected: page(bar: 48, height: 165))
    }

    @Test func identicalObjectsAtSixtyHzSettleWhileMatchingAndComparingAreSlow() async throws {
        let rig = try Rig()
        try await rig.begin(page(bar: 48))
        let preview = rig.session.preview
        rig.matcher.afterMatch = { try await Task.sleep(for: .milliseconds(45)) }
        rig.matcher.comparisonDelay = .milliseconds(45)
        for _ in 0..<220 {
            rig.advance(50)
            rig.send(page(bar: 48), after: 1)
            try await Task.sleep(for: .milliseconds(16))
            if !rig.notices.isEmpty { break }
        }
        #expect(rig.notices == [.stalled] && rig.session.state.mode == .manual)
        #expect(rig.matcher.comparisons > 0 && rig.distance >= 42)
        #expect(rig.session.preview === preview)
        try await verifyOutput(rig, .copy, expected: page(bar: 48))
    }

    @Test(arguments: [false, true])
    func slowerPixelComparisonStillAdvancesDuringContinuousInput(slowMatch: Bool) async throws {
        let rig = try Rig()
        try await rig.begin(page(bar: 48))
        try await rig.batch()
        rig.matcher.delayMatch = true
        rig.matcher.comparisonDelay = .milliseconds(45)
        if slowMatch { rig.matcher.afterMatch = { try await Task.sleep(for: .milliseconds(45)) } }
        rig.send(page(bar: 48))
        try await rig.wait { rig.matcher.held != nil }
        let checks = rig.checks
        rig.send(page(bar: 48), after: 16)
        try await rig.wait { rig.checks > checks }
        rig.release()
        try await rig.wait { rig.matcher.comparisons > 0 }
        for _ in 0..<24 {
            rig.advance(15)
            rig.send(page(bar: 48), after: 1)
            try await Task.sleep(for: .milliseconds(16))
            if rig.distance > 21 { break }
        }
        #expect(rig.distance > 21)
        #expect(rig.matcher.comparisons <= 2)
        try await verifyOutput(rig, .save, expected: page(bar: 48))
    }

    @Test func queuedRecoveryAfterRejectedFrameConsumesRetryWithoutIdle() async throws {
        let rig = try Rig()
        try await rig.begin(page(bar: 48))
        try await rig.batch()
        rig.matcher.delayMatch = true
        rig.send(page(offset: 400, bar: 48))
        try await rig.wait { rig.matcher.held != nil }
        let checks = rig.checks
        rig.send(page(offset: 21, bar: 48), after: 600)
        try await rig.wait { rig.checks > checks }
        rig.release()
        try await rig.wait {
            if rig.session.state.pixelSize?.height == 165 { return true }
            rig.advance(100)
            return rig.session.state.phase != .capturing || rig.distance > 21
        }
        #expect(rig.session.state.phase == .capturing && rig.distance == 21)
        try #require(rig.session.state.pixelSize?.height == 165)
        try await verifyOutput(rig, .copy, expected: page(bar: 48, height: 165))
    }

    @Test func queuedRejectsStillExhaustThreeRetriesAndKeepTheOriginalReference() async throws {
        let rig = try Rig()
        try await rig.begin(page(bar: 48))
        try await rig.batch()
        rig.matcher.afterMatch = { [weak rig] in
            guard let rig, rig.matcher.matches <= 5 else { return }
            let checks = rig.checks
            rig.send(page(offset: 400, bar: 48), after: 16)
            try await rig.wait { rig.checks > checks }
        }
        rig.send(page(offset: 400, bar: 48))
        try await rig.wait { rig.session.state.needsRollback }
        #expect(rig.matcher.matches == 5 && rig.distance == 21)
        #expect(rig.session.state.mode == .manual)
        rig.matcher.afterMatch = nil
        rig.send(page(bar: 48))
        try await rig.wait { !rig.session.state.needsRollback }
        rig.send(page(offset: 12, bar: 48))
        try await rig.wait { rig.session.state.pixelSize?.height == 156 }
        try await verifyOutput(rig, .copy, expected: page(bar: 48, height: 156))
    }

    @Test func changingStorageWithIdenticalPixelsCannotExtendABatchIndefinitely() async throws {
        let rig = try Rig()
        let first = page(bar: 48)
        let other = page(bar: 48, alternate: true)
        try #require(first.bitmapInfo != other.bitmapInfo)
        try #require(await ScrollCaptureSession.identical(first, other))
        try await rig.begin(first)
        try await rig.batch()
        rig.matcher.afterMatch = { try await Task.sleep(for: .milliseconds(45)) }
        rig.matcher.comparisonDelay = .milliseconds(45)
        rig.send(page(bar: 48))
        // Keep replacing the pending sample with a different pixel layout
        // from the buffer in flight, even while the comparator is busy.
        for _ in 0..<32 {
            let alternate = rig.matcher.matches.isMultiple(of: 2)
            rig.advance(15)
            rig.send(page(bar: 48, alternate: alternate), after: 1)
            try await Task.sleep(for: .milliseconds(16))
            if rig.distance > 21 { break }
        }
        #expect(rig.distance > 21)
        try await verifyOutput(rig, .copy, expected: page(bar: 48))
    }

    @Test(arguments: [false, true])
    func motionAfterTheFrozenSampleIsCarriedWithoutPayingForTheNextBatch(bottom: Bool) async throws {
        let rig = try Rig()
        if bottom { rig.position = .init(value: 1, maximum: 1) }
        try await rig.begin(page(bar: 48))
        if bottom {
            try await rig.wait { rig.reads > 0 }
            rig.advance()
            try await rig.wait { rig.reads >= 2 }
            rig.send(page(bar: 48))
            try await rig.wait { rig.reads >= 3 }
        } else {
            try await rig.batch()
        }
        rig.matcher.delayMatch = true
        rig.matcher.delayComparison = true
        rig.send(page(bar: 48))
        try await rig.wait { rig.matcher.held != nil }

        func enqueue(_ offset: Int) async throws {
            let checks = rig.checks
            rig.send(page(offset: offset, bar: 48), after: 10)
            try await rig.wait { rig.checks > checks }
        }
        try await enqueue(0)
        rig.release()
        try await rig.wait { rig.matcher.compared != nil }
        rig.matcher.delayComparison = true
        try await enqueue(0)
        rig.release()
        try await rig.wait { rig.matcher.compared != nil }
        rig.matcher.delayMatch = true
        try await enqueue(0)
        rig.release()
        try await rig.wait { rig.matcher.held != nil }
        // This image reached the session after the final comparison cutoff.
        try await enqueue(21)
        rig.release()
        try await rig.wait { rig.session.state.pixelSize?.height == 165 || rig.session.state.phase != .capturing }
        try #require(rig.session.state.pixelSize?.height == 165)
        #expect(rig.distance == (bottom ? 0 : 21) && rig.matcher.comparisons == 2)
        if !bottom { try await rig.batch() }
        rig.advance(2_001)
        #expect(rig.session.state.phase == .stopped(.interrupted))
        try await verifyOutput(rig, .copy, expected: page(bar: 48, height: 165))
    }
}

extension ScrollCaptureSessionTests {
    /// Suspend the last stability match while the source is still live.
    private func closingRig(bottom: Bool, offset: Int = 0) async throws -> Rig {
        let rig = try Rig()
        if bottom { rig.position = .init(value: 1, maximum: 1) }
        try await rig.begin(page(offset: offset, bar: 48))
        if bottom {
            try await rig.wait { rig.reads > 0 }
            rig.advance()
            try await rig.wait { rig.reads >= 2 }
            rig.send(page(offset: offset, bar: 48))
            try await rig.wait { rig.reads >= 3 }
        } else {
            for index in 1...3 {
                try await rig.batch()
                rig.send(page(offset: offset, bar: 48), after: 800)
                try await rig.wait { rig.matcher.matches == index + 1 }
            }
            try await rig.batch()
        }
        rig.matcher.delayMatch = true
        rig.matcher.delayComparison = true
        rig.send(page(offset: offset, bar: 48), after: bottom ? 70 : 800)
        try await rig.wait { rig.matcher.held != nil }

        // Replace the candidate during both comparisons, then again while
        // matching the boundary so the policy proposes a stop.
        for step in 0..<4 {
            let checks = rig.checks
            rig.send(page(offset: offset, bar: 48), after: 10)
            try await rig.wait { rig.checks > checks }
            if step == 1 { rig.matcher.delayComparison = true }
            if step >= 2 { rig.matcher.delayMatch = true }
            rig.release()
            if step < 2 { try await rig.wait { rig.matcher.compared != nil } }
            else { try await rig.wait { rig.matcher.held != nil } }
        }
        return rig
    }

    @Test(arguments: [false, true])
    func closingChangeReplacesThePendingStopWithTheActualTail(bottom: Bool) async throws {
        let rig = try await closingRig(bottom: bottom)
        let distance = rig.distance
        let checks = rig.checks
        rig.send(page(offset: 21, bar: 48), after: 10)
        try await rig.wait { rig.checks > checks }
        rig.release()
        try await rig.wait {
            rig.session.state.pixelSize?.height == 165 || rig.session.state.phase != .capturing || !rig.notices.isEmpty
        }
        try #require(rig.session.state.pixelSize?.height == 165)
        #expect(rig.distance == distance && rig.notices.isEmpty && rig.session.state.mode == .automatic)
        if bottom {
            rig.idle()
            try await rig.wait { rig.session.state.phase == .stopped(.bottom) }
        }
        try await verifyOutput(rig, .copy, expected: page(bar: 48, height: 165))
    }

    @Test(arguments: [false, true])
    func closingWithEquivalentNewBuffersTerminatesWithoutMoreMatches(bottom: Bool) async throws {
        let rig = try await closingRig(bottom: bottom)
        let prior = rig.matcher.matches
        rig.matcher.afterMatch = { [weak rig] in
            guard let rig, rig.matcher.matches < prior + 8 else { return }
            let checks = rig.checks
            rig.send(page(bar: 48, alternate: true), after: 1)
            try await rig.wait { rig.checks > checks }
        }
        rig.release()
        try await rig.wait { rig.session.state.phase == .stopped(.bottom) || !rig.notices.isEmpty }
        #expect(rig.matcher.matches == prior + 1)
        #expect(rig.notices == (bottom ? [] : [.stalled]))
        try await verifyOutput(rig, .save, expected: page(bar: 48))
    }

    @Test func closingReverseMovementStillChargesTheRetryBudget() async throws {
        let rig = try await closingRig(bottom: true, offset: 21)
        let prior = rig.matcher.matches
        rig.matcher.afterMatch = { [weak rig] in
            guard let rig, rig.matcher.matches <= prior + 5 else { return }
            let checks = rig.checks
            rig.send(page(bar: 48), after: 1)
            try await rig.wait { rig.checks > checks }
        }
        rig.release()
        try await rig.wait { rig.session.state.needsRollback || rig.session.state.phase != .capturing }
        #expect(rig.session.state.mode == .manual && rig.session.state.needsRollback)
        #expect(rig.matcher.matches == prior + 5 && rig.distance == 0)
        try await verifyOutput(rig, .copy, expected: page(offset: 21, bar: 48))
    }
}
