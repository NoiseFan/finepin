import Foundation

/// The display timestamps and all policy deadlines share the host clock.
/// Timer jitter never earns a burst of wheel deliveries.
@MainActor
struct ScrollCaptureSessionClock {
    let now: @MainActor () -> Duration
    let schedule: @MainActor (@escaping @MainActor () -> Void) -> Task<Void, Never>?

    static var live: Self { Self(now: { ScrollStreamObservation.time() }, schedule: startTimer) }

    private static func startTimer(_ tick: @escaping @MainActor () -> Void) -> Task<Void, Never>? {
        Task { @MainActor in
            let clock = ContinuousClock()
            let interval = Duration.nanoseconds(16_666_667)
            var next = clock.now
            while !Task.isCancelled {
                next += interval
                if next < clock.now { next = clock.now + interval }
                do { try await clock.sleep(until: next) } catch { return }
                tick()
            }
        }
    }
}

/// Never queue AX calls behind a slow application. In particular, invalidating
/// a focus must not free the slot until its actual read has returned.
@MainActor
final class ScrollCaptureSessionPositions {
    static let lifetime = Duration.milliseconds(150)
    private let clock: ScrollCaptureSessionClock
    private var task: Task<Void, Never>?
    private var reading: (at: Duration, value: ScrollPolicy.Position?)?
    private var confirmation: (deadline: Duration, reply: CheckedContinuation<ScrollPolicy.Position?, Never>)?
    private var started: Duration?

    init(clock: ScrollCaptureSessionClock) { self.clock = clock }

    func reset() {
        task?.cancel()
        reading = nil
        finish(nil)
        started = nil
    }

    func poll(_ wheel: ScrollWheel, at now: Duration) {
        if let confirmation, now >= confirmation.deadline { finish(nil) }
        if started == nil { started = now }
        guard task == nil else { return }
        let confirming = confirmation != nil
        task = Task { [weak self] in
            guard !Task.isCancelled else { self?.task = nil; return }
            let result = await wheel.position()
            guard let self else { return }
            task = nil
            guard !Task.isCancelled else { return }
            let value = result.map { ScrollPolicy.Position(value: $0.value, maximum: $0.maximum) }
            reading = (now, value)
            if let confirmation {
                let time = clock.now()
                if confirming {
                    finish(time < confirmation.deadline ? value : nil)
                } else {
                    poll(wheel, at: time)
                }
            }
        }
    }

    func awaitingFirst(at now: Duration) -> Bool {
        guard let started else { return false }
        return reading == nil && now - started < Self.lifetime
    }

    func latest(at now: Duration) -> ScrollPolicy.Position? {
        guard let reading, now - reading.at < Self.lifetime else { return nil }
        return reading.value
    }

    /// A cached reading can propose a page end, never confirm it. A read
    /// already in flight predates the match and must release its slot first.
    func recheck(_ wheel: ScrollWheel, at now: Duration) async -> ScrollPolicy.Position? {
        await withCheckedContinuation { reply in
            confirmation = (now + Self.lifetime, reply)
            poll(wheel, at: now)
        }
    }

    private func finish(_ value: ScrollPolicy.Position?) {
        let reply = confirmation?.reply
        confirmation = nil
        reply?.resume(returning: value)
    }
}
