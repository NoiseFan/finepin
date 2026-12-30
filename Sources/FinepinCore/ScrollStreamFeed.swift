import CoreGraphics
import CoreMedia
import Foundation
import os

struct ScrollStreamObservation: Sendable {
    enum Kind { case complete, idle }

    let kind: Kind
    let image: CGImage
    /// SCStreamFrameInfo.displayTime, in mach absolute units. An idle sample
    /// confirms the latest *captured* image, not the stitcher's reference.
    let displayTime: UInt64

    static func mark() -> UInt64 { mach_absolute_time() }

    // Use this clock for both policy input and observations. A mach tick
    // is not necessarily a nanosecond.
    static func time(at mark: UInt64 = mark()) -> Duration {
        .seconds(CMClockMakeHostTimeFromSystemUnits(mark).seconds)
    }

    var time: Duration { Self.time(at: displayTime) }

    func isNewer(than mark: UInt64) -> Bool { displayTime > mark }
}

/// The sample queue can outrun both startup and matching. Coalesce to the
/// newest complete image and its latest idle, without letting an idle evict
/// the first image or retimestamping a queued sample at delivery.
final class ScrollStreamFeed: Sendable {
    private struct State {
        var image: CGImage?
        var complete: UInt64?
        var idle: UInt64?
        var lastTime: UInt64 = 0
        var finished = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let signal = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    var arrivals: AsyncStream<Void> { signal.stream }
    var finished: Bool { state.withLock { $0.finished } }
    private let size: CGSize

    init(size: CGSize) { self.size = size }

    func complete(_ image: CGImage, at time: UInt64) {
        guard CGSize(width: image.width, height: image.height) == size else { finish(); return }
        let accepted = state.withLock { state in
            guard !state.finished, time > state.lastTime else { return false }
            state.image = image
            state.lastTime = time
            state.complete = time
            state.idle = nil
            return true
        }
        if accepted { signal.continuation.yield() }
    }

    func idle(at time: UInt64) {
        let accepted = state.withLock { state in
            guard !state.finished, time > state.lastTime else { return false }
            state.lastTime = time
            guard state.image != nil else { return false }
            state.idle = time
            return true
        }
        if accepted { signal.continuation.yield() }
    }

    func take() -> [ScrollStreamObservation] {
        state.withLock { state in
            guard let image = state.image else { return [] }
            var result: [ScrollStreamObservation] = []
            if let time = state.complete {
                result.append(ScrollStreamObservation(kind: .complete, image: image, displayTime: time))
            }
            if let time = state.idle {
                result.append(ScrollStreamObservation(kind: .idle, image: image, displayTime: time))
            }
            state.complete = nil
            state.idle = nil
            return result
        }
    }

    func finish() {
        state.withLock { $0 = State(finished: true) }
        signal.continuation.finish()
    }
}

@MainActor
protocol ScrollStreamDriver: AnyObject {
    func start() async throws
    func stop() async throws
}

/// Single-use. A nil observation signals failure or interruption. Explicit
/// stop (including a stop during startup) is silent.
@MainActor
final class ScrollStream {
    typealias Connect = @MainActor (PinSource, ScrollStreamFeed) async throws -> any ScrollStreamDriver

    private let source: PinSource
    private let current: @MainActor () -> PinDisplaySignature?
    private let connect: Connect
    private let feed: ScrollStreamFeed
    private var owner: PinStreamOwner?
    private var task: Task<Void, Never>?
    private var closed = false
    private var callback: (@MainActor (ScrollStreamObservation?) -> Void)?

    init(source: PinSource, current: @escaping @MainActor () -> PinDisplaySignature?,
         connect: @escaping Connect) {
        self.source = source
        self.current = current
        self.connect = connect
        feed = ScrollStreamFeed(size: source.selection.size)
    }

    func start(_ deliver: @escaping @MainActor (ScrollStreamObservation?) -> Void) {
        guard !closed, task == nil else { return }
        callback = deliver
        guard validateSource(), let expected = source.signature else { return }
        let owner = PinStreamOwner(expected: expected) { status in
            if status == .stopFailed { NSLog("Finepin: scroll stream cleanup failed") }
        }
        self.owner = owner
        task = Task { [weak self, source, current, connect, feed] in
            defer {
                owner.requestStop()
                feed.finish()
                self?.interrupt()
            }
            guard self?.closed == false, !Task.isCancelled,
                  let driver = try? await connect(source, feed),
                  self?.closed == false, current() == expected,
                  await owner.start({ try await driver.start() }, stop: { try await driver.stop() }),
                  self?.closed == false, owner.accepts(current()) else { return }
            for await _ in feed.arrivals {
                for observation in feed.take() {
                    guard self?.closed == false, !feed.finished, owner.accepts(current()) else { return }
                    self?.callback?(observation)
                }
            }
        }
    }

    /// The caller owns deadlines. It can check permission and display
    /// identity even while waiting for the first sample or during silence.
    @discardableResult
    func validateSource() -> Bool {
        guard !closed else { return false }
        guard let expected = source.signature, current() == expected else {
            interrupt()
            return false
        }
        return true
    }

    private func interrupt() {
        let notify = callback
        stop()
        notify?(nil)
    }

    func stop() {
        guard !closed else { return }
        closed = true
        callback = nil
        feed.finish()
        owner?.requestStop()
        // A late successful start must reach PinStreamOwner's stop path.
        if owner?.status != .stopRequested { task?.cancel() }
        task = nil
    }

    deinit { task?.cancel() }
}
