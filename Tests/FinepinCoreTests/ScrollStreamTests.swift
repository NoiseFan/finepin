import CoreMedia
import Foundation
import Testing
@testable import FinepinCore

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ScrollStreamTests {
    private let size = CGSize(width: 36, height: 32)

    @Test func onlyFreshIdleCanConfirmTheLastCompleteImage() throws {
        let feed = ScrollStreamFeed(size: size)
        let image = MosaicReference.pattern(36, 32)
        feed.idle(at: 10)
        feed.complete(image, at: 9)
        #expect(feed.take().isEmpty)
        feed.complete(image, at: 20)
        feed.idle(at: 20)
        feed.idle(at: 18)
        let first = feed.take()
        #expect(first.map(\.kind) == [.complete])
        #expect(first.map(\.displayTime) == [20])
        #expect(feed.take().isEmpty)
        feed.idle(at: 24)
        let idle = try #require(feed.take().first)
        #expect(idle.kind == .idle && idle.image === image)
        #expect(!idle.isNewer(than: 24) && idle.isNewer(than: 23))
        feed.idle(at: 24)
        feed.complete(MosaicReference.pattern(36, 32), at: 21)
        #expect(feed.take().isEmpty)
    }

    @Test func queuedImageRetainsItsOwnTimeWhenIdleOvertakesConsumption() throws {
        let feed = ScrollStreamFeed(size: size)
        let latest = MosaicReference.pattern(36, 32)
        feed.complete(MosaicReference.pattern(36, 32), at: 10)
        feed.idle(at: 11)
        feed.complete(latest, at: 14)
        feed.idle(at: 16)
        feed.idle(at: 17)
        let items = feed.take()
        #expect(items.map(\.kind) == [.complete, .idle])
        #expect(items.map(\.displayTime) == [14, 17])
        #expect(items.map { $0.isNewer(than: 15) } == [false, true])
        #expect(items.allSatisfy { $0.image === latest })
        #expect(feed.take().isEmpty)
    }

    @Test func hostTicksUseTheSameDurationScaleAsBatchMarks() throws {
        let ticks = CMClockConvertHostTimeToSystemUnits(CMTime(value: 3, timescale: 2))
        let feed = ScrollStreamFeed(size: size)
        feed.complete(MosaicReference.pattern(36, 32), at: ticks)
        let item = try #require(feed.take().first)
        #expect(item.time == .milliseconds(1_500))
        #expect(item.time == ScrollStreamObservation.time(at: ticks))
        let before = ScrollStreamObservation.mark()
        #expect(ScrollStreamObservation.time() >= ScrollStreamObservation.time(at: before))
    }

    @Test func badDimensionsAreTerminalAndDiscardBufferedObservations() {
        let feed = ScrollStreamFeed(size: size)
        let image = MosaicReference.pattern(36, 32)
        feed.complete(image, at: 1)
        feed.idle(at: 2)
        feed.complete(MosaicReference.pattern(32, 36), at: 3)
        feed.complete(image, at: 4)
        feed.idle(at: 5)
        #expect(feed.finished && feed.take().isEmpty)
    }

    @MainActor
    private final class Signal {
        private let pair = AsyncStream<Void>.makeStream()
        func send() { pair.continuation.yield() }
        func wait() async { for await _ in pair.stream { return } }
    }

    @MainActor
    private final class Driver: ScrollStreamDriver {
        let started = Signal()
        let release = Signal()
        let stopped = Signal()
        let notified = Signal()
        var delayStart = false
        var stops = 0
        var feed: ScrollStreamFeed?
        var events: [ScrollStreamObservation.Kind?] = []
        var current: PinDisplaySignature?

        func makeStream() throws -> ScrollStream {
            let frame = CGRect(x: -400, y: 0, width: 400, height: 300)
            let signature = PinDisplaySignature(id: 7, frame: frame, scale: 2,
                                                pixels: CGSize(width: 800, height: 600), rotation: 0, mode: 5)
            current = signature
            let source = try #require(PinSource(displayID: 7, displaySize: frame.size, imageSize: signature.pixels,
                                                selection: CGRect(x: 12, y: 14, width: 36, height: 32),
                                                signature: signature))
            return ScrollStream(source: source, current: { self.current }, connect: { _, feed in
                self.feed = feed
                return self
            })
        }

        func start() async throws {
            started.send()
            if delayStart { await release.wait() }
        }

        func stop() async throws {
            stops += 1
            stopped.send()
        }

        func record(_ item: ScrollStreamObservation?) {
            events.append(item?.kind)
            notified.send()
        }
    }

    @Test func silentSourceCanBeInvalidatedDuringStartupOrWhileRunning() async throws {
        for delayed in [false, true] {
            let driver = Driver()
            driver.delayStart = delayed
            let stream = try driver.makeStream()
            stream.start(driver.record)
            await driver.started.wait()
            #expect(stream.validateSource() && driver.events.isEmpty)
            driver.current = nil
            #expect(!stream.validateSource())
            #expect(!stream.validateSource())
            driver.release.send()
            await driver.stopped.wait()
            #expect(driver.events == [nil] && driver.stops == 1)
        }
    }

    @Test func cancellationDuringStartNeverPublishesALateFrame() async throws {
        let driver = Driver()
        driver.delayStart = true
        let stream = try driver.makeStream()
        stream.start(driver.record)
        await driver.started.wait()
        stream.stop()
        stream.stop()
        driver.feed?.complete(MosaicReference.pattern(36, 32), at: 30)
        driver.release.send()
        await driver.stopped.wait()
        #expect(driver.events.isEmpty && driver.stops == 1)
    }

    @Test func sourceRecheckedBetweenBufferedCompleteAndIdle() async throws {
        let driver = Driver()
        driver.delayStart = true
        let stream = try driver.makeStream()
        stream.start { item in
            driver.record(item)
            driver.current = nil
        }
        await driver.started.wait()
        driver.feed?.complete(MosaicReference.pattern(36, 32), at: 10)
        driver.feed?.idle(at: 12)
        driver.release.send()
        await driver.stopped.wait()
        #expect(driver.events == [.complete, nil] && driver.stops == 1)
    }

    @Test func unexpectedFinishBeforeOrAfterFirstFrameReportsExactlyOnce() async throws {
        for hasFrame in [false, true] {
            let driver = Driver()
            let stream = try driver.makeStream()
            stream.start(driver.record)
            await driver.started.wait()
            if hasFrame {
                driver.feed?.complete(MosaicReference.pattern(36, 32), at: 10)
                await driver.notified.wait()
            }
            driver.feed?.finish()
            driver.feed?.finish()
            await driver.stopped.wait()
            stream.stop()
            #expect(driver.events == (hasFrame ? [.complete, nil] : [nil]))
            #expect(driver.stops == 1)
        }
    }

    @Test func invalidInitialSourceAndExplicitStopDoNotConnect() throws {
        let driver = Driver()
        let invalid = try driver.makeStream()
        driver.current = nil
        invalid.start(driver.record)
        invalid.start(driver.record)
        let closed = try driver.makeStream()
        closed.stop()
        closed.start(driver.record)
        #expect(driver.events == [nil] && driver.feed == nil)
    }
}
