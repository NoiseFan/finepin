/// One proposal per tick. Only a synchronous acknowledgement from the
/// input adapter counts as motion. Never accumulate credit for missed ticks.
struct ScrollPolicyMotion: Sendable {
    final class Wheel: Sendable {
        let points: Int
        fileprivate let nextPost: Duration

        fileprivate init(points: Int, nextPost: Duration) {
            self.points = points
            self.nextPost = nextPost
        }
    }

    private let speed: Double
    let limit: Int
    private var remainder = 0.0
    private var nextPost: Duration?
    private var proposal: Wheel?
    private var distance = 0
    private(set) var waitingSince: Duration?

    init(heightInPoints: Double) {
        speed = min(480, max(80, heightInPoints * 0.6))
        // Reserve overlap for the moving body when fixed bars consume
        // part of the selection. This cap is independent of tick speed.
        limit = Int(exactly: (heightInPoints * 0.20).rounded(.down)) ?? 0
    }

    var hasPosted: Bool { distance > 0 }

    mutating func propose(at now: Duration) -> Wheel? {
        // Keep the 60 Hz timer's phase through ordinary jitter. Rebase on
        // the current tick after a delay, never on the completion of I/O.
        let due = nextPost ?? now
        let tolerance = Duration.milliseconds(3)
        guard waitingSince == nil, now >= due - tolerance, proposal == nil else { return nil }
        let points = min(Int((remainder + speed) / 60), limit - distance)
        guard points > 0 else { return nil }
        let anchor = now > due + tolerance ? now : due
        let wheel = Wheel(points: points, nextPost: anchor + .nanoseconds(16_666_667))
        proposal = wheel
        return wheel
    }

    mutating func posted(_ wheel: Wheel, at now: Duration) {
        guard proposal === wheel else { return }
        proposal = nil
        remainder = (remainder + speed).truncatingRemainder(dividingBy: 60)
        distance += wheel.points
        nextPost = wheel.nextPost
        if distance == limit { wait(at: now) }
    }

    mutating func wait(at now: Duration) {
        proposal = nil
        waitingSince = now
    }

    mutating func reset() {
        proposal = nil
        distance = 0
        waitingSince = nil
    }
}
