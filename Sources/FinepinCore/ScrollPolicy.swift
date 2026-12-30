import Foundation

enum ScrollMode: String, CaseIterable, Sendable {
    case manual
    case automatic
}

struct ScrollPreferences {
    private let defaults: UserDefaults
    private let key = "capture.scroll.mode"

    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    var mode: ScrollMode {
        get { defaults.string(forKey: key).flatMap(ScrollMode.init(rawValue:)) ?? .manual }
        nonmutating set { defaults.set(newValue.rawValue, forKey: key) }
    }
}

/// One locked selection per session. All times are elapsed durations from
/// the same monotonic origin. The caller owns pixels, target and I/O.
struct ScrollPolicy: Sendable {
    enum Phase: Equatable, Sendable {
        case preparing, capturing, stopped(Stop), generating(Output)
        case startFailed, completed, cancelled
    }

    enum Stop: Sendable { case bottom, imageLimit, interrupted }
    enum Output: Sendable { case copy, save, editor }
    enum Notice: Sendable { case stalled, targetLeft }
    enum Stitch: Sendable { case appended, appendedAtLimit, unchanged, rejected, imageLimit }

    struct Position: Equatable, Sendable {
        let value: Double
        let maximum: Double?

        fileprivate var atBottom: Bool {
            guard let maximum, maximum.isFinite, maximum > 0 else { return false }
            return value.isFinite && value >= maximum
        }
    }

    /// Bind a new center target on each entry into automatic mode.
    final class Target: Sendable { fileprivate init() {} }

    final class Match: Sendable {
        fileprivate let observedAt: Duration
        fileprivate let position: Position?
        let carried: Bool

        fileprivate init(observedAt: Duration, position: Position?, carried: Bool = false) {
            self.observedAt = observedAt
            self.position = position
            self.carried = carried
        }
    }

    private(set) var phase = Phase.preparing
    private(set) var mode: ScrollMode
    private(set) var target: Target?
    private(set) var menuOpen = false
    private(set) var needsRollback = false
    private var notice: Notice?
    private var motion: ScrollPolicyMotion
    private var pending: Match?
    private var observationFloor = Duration.zero
    private var lastManualInput: Duration?
    private var bottomCandidate: Position?
    private var latestAutomaticPosition: Position?
    private var lastReadableValue: Double?
    private var positionChanged = false
    private var stallStart: Duration?
    private var failures = 0
    private var retryFailures = 0
    private var retrying = false

    init(heightInPoints: Double, mode: ScrollMode) {
        self.mode = mode
        motion = ScrollPolicyMotion(heightInPoints: heightInPoints)
        if motion.limit <= 0 { phase = .startFailed }
    }

    var selectionLocked: Bool {
        switch phase {
        case .preparing, .capturing, .stopped, .generating: true
        case .startFailed, .completed, .cancelled: false
        }
    }

    var isCapturing: Bool { phase == .preparing || phase == .capturing }

    var canOutput: Bool {
        switch phase {
        case .capturing, .stopped: !menuOpen
        default: false
        }
    }

    var canToggle: Bool { phase == .capturing && !menuOpen && !needsRollback }

    /// While non-nil, request a settled observation strictly after this
    /// instant. This also covers retries and confirmation at the page end.
    var automaticObservationAfter: Duration? {
        guard target != nil, !menuOpen, pending == nil else { return nil }
        return motion.waitingSince
    }

    @discardableResult
    mutating func acceptFirstFrame(at now: Duration, atLimit: Bool = false) -> Bool {
        guard phase == .preparing else { return false }
        if atLimit {
            endCapture(.stopped(.imageLimit))
            return true
        }
        phase = .capturing
        observationFloor = now
        if mode == .automatic { target = Target() }
        return true
    }

    /// Call only for physical input. The adapter samples the AX position
    /// under this input, not under a subsequently moved pointer.
    mutating func forwardManualWheel(insideSelection: Bool, vertical: Bool, at now: Duration) -> Bool {
        guard phase == .capturing, !menuOpen, mode == .manual, insideSelection, vertical else { return false }
        lastManualInput = now
        bottomCandidate = nil
        return true
    }

    mutating func toggle(at now: Duration, isRepeat: Bool = false) {
        guard canToggle, !isRepeat else { return }
        changeMode(to: mode == .manual ? .automatic : .manual, at: now)
    }

    private mutating func changeMode(to next: ScrollMode, at now: Duration) {
        mode = next
        target = next == .automatic ? Target() : nil
        needsRollback = retrying
        retrying = false
        failures = 0
        retryFailures = 0
        lastManualInput = nil
        notice = nil
        invalidateObservations(at: now)
    }

    @discardableResult
    mutating func openMenu(insideSelection: Bool, at now: Duration) -> Bool {
        guard phase == .capturing, insideSelection, !menuOpen else { return false }
        menuOpen = true
        invalidateObservations(at: now)
        return true
    }

    func canSelect(_ choice: ScrollMode) -> Bool {
        menuOpen && (choice == .manual || !needsRollback)
    }

    mutating func closeMenu(selecting choice: ScrollMode? = nil, at now: Duration) {
        guard menuOpen else { return }
        if let choice, !canSelect(choice) { return }
        menuOpen = false
        if let choice, choice != mode {
            changeMode(to: choice, at: now)
        } else {
            invalidateObservations(at: now)
        }
    }

    private mutating func invalidateObservations(at now: Duration) {
        pending = nil
        observationFloor = now
        latestAutomaticPosition = nil
        lastReadableValue = nil
        positionChanged = false
        stallStart = nil
        bottomCandidate = nil
        // A menu or rapid toggle must not grant a second batch budget
        // until motion already delivered has a fresh observation.
        let outstanding = motion.hasPosted || motion.waitingSince != nil
        motion.reset()
        if outstanding || retrying { motion.wait(at: now) }
    }

    mutating func takeNotice() -> Notice? {
        defer { notice = nil }
        return notice
    }

    mutating func targetLeft(_ previous: Target, at now: Duration) {
        guard previous === target else { return }
        menuOpen = false
        changeMode(to: .manual, at: now)
        notice = .targetLeft
    }

    /// Tick at about 60 Hz, validating the original center target even
    /// during matching. Pass the tick time here, post downward synchronously
    /// and give didPost the delivery time, or report targetLeft on failure.
    mutating func nextWheel(at now: Duration, targetIsCurrent: Bool,
                            position: Position?) -> ScrollPolicyMotion.Wheel? {
        guard let target, !menuOpen else { return nil }
        guard targetIsCurrent else {
            targetLeft(target, at: now)
            return nil
        }
        checkTimeout(at: now)
        guard phase == .capturing else { return nil }
        // AX can report movement between the final post and the result,
        // even when the observation itself has no readable position.
        trackPosition(position)
        guard pending == nil, motion.waitingSince == nil else { return nil }
        if position?.atBottom == true {
            motion.wait(at: now)
            return nil
        }
        return motion.propose(at: now)
    }

    mutating func didPost(_ wheel: ScrollPolicyMotion.Wheel, at now: Duration) {
        motion.posted(wheel, at: now)
    }

    mutating func checkTimeout(at now: Duration) {
        guard let start = automaticObservationAfter, now - start >= .seconds(2) else { return }
        streamEnded()
    }

    /// Submit a complete frame or a new settled observation. A stale
    /// capture delivered after the batch cannot confirm that batch.
    mutating func beginMatch(observedAt: Duration, now: Duration, position: Position?) -> Match? {
        checkTimeout(at: now)
        guard phase == .capturing, !menuOpen, pending == nil,
              observedAt > observationFloor, observedAt <= now else { return nil }
        if mode == .automatic {
            guard let start = automaticObservationAfter, observedAt > start else { return nil }
            trackPosition(position)
        }
        observationFloor = observedAt
        let match = Match(observedAt: observedAt, position: position)
        pending = match
        return match
    }

    /// A complete frame arriving after a frozen batch boundary still
    /// belongs to the canvas, but cannot confirm any subsequent delivery.
    mutating func beginCarriedMatch(observedAt: Duration, now: Duration) -> Match? {
        guard phase == .capturing, mode == .automatic, pending == nil, !menuOpen,
              observedAt > observationFloor, observedAt <= now else { return nil }
        observationFloor = observedAt
        let match = Match(observedAt: observedAt, position: nil, carried: true)
        pending = match
        return match
    }

    /// A frame captured while matching belongs to this same delivery. Keep
    /// the pending gate closed across the handoff, even if resolving an
    /// append would normally start a new wait at the current clock time.
    mutating func advance(_ match: Match, past result: Stitch, to observedAt: Duration,
                          now: Duration, position: Position?) -> Match? {
        guard pending === match, observedAt > observationFloor, observedAt <= now,
              !needsRollback else { return nil }
        switch result {
        case .rejected where mode == .automatic:
            // Charge the failed attempt exactly once. A coalesced frame
            // captured after it already qualifies as an in-place retry.
            resolve(result, for: match, at: now)
            guard mode == .automatic else { return nil }
        case .appended:
            guard resolve(result, for: match, at: now, manualPosition: position) else { return nil }
        case .unchanged:
            break
        default:
            return nil
        }
        // An unchanged intermediate observation cannot end the batch or
        // confirm a stall. Its successor still accounts for the posted input.
        if mode == .automatic { trackPosition(position) }
        observationFloor = observedAt
        let next = Match(observedAt: observedAt, position: position)
        pending = next
        return next
    }

    /// Commit the candidate image and replace the reference only on true.
    /// In manual mode re-read the same wheel target just before resolving.
    /// A missing reading cannot confirm bottom. Automatic mode uses the
    /// latest tick or observation, including an unreadable position.
    @discardableResult
    mutating func resolve(_ result: Stitch, for match: Match, at now: Duration,
                          manualPosition: Position? = nil) -> Bool {
        guard pending === match else { return false }
        pending = nil
        if match.carried {
            // Keep any new wheel budget and observation deadline intact.
            if result == .unchanged { return false }
            if result == .appended {
                failures = 0
                retryFailures = 0
                retrying = false
                stallStart = nil
                bottomCandidate = nil
                return true
            }
        }
        let posted = motion.hasPosted
        motion.reset()
        defer { positionChanged = false }
        // During rollback even a plausible forward seam may be old content.
        // Only a return to the reliable reference unlocks future appends.
        guard !needsRollback || result == .unchanged else { return false }
        switch result {
        case .imageLimit, .appendedAtLimit:
            endCapture(.stopped(.imageLimit))
            return result == .appendedAtLimit
        case .rejected:
            rejected(at: now)
            return false
        case .appended:
            failures = 0
            stallStart = nil
        case .unchanged:
            break
        }
        retrying = false
        retryFailures = 0
        needsRollback = false
        if mode == .manual {
            guard let input = lastManualInput, match.observedAt > input else { return result == .appended }
        }
        let latest = mode == .manual ? manualPosition : latestAutomaticPosition
        if let position = match.position, position.atBottom, latest == position {
            if bottomCandidate == position && result == .unchanged {
                endCapture(.stopped(.bottom))
            } else {
                bottomCandidate = position
                if mode == .automatic { motion.wait(at: now) }
            }
        } else {
            bottomCandidate = nil
            if posted && !positionChanged && result == .unchanged {
                checkStall(observedAt: match.observedAt, now: now)
            }
        }
        return result == .appended
    }

    private mutating func rejected(at now: Duration) {
        bottomCandidate = nil
        stallStart = nil
        guard mode == .automatic else {
            needsRollback = true
            return
        }
        failures += 1
        if retrying { retryFailures += 1 }
        retrying = true
        if retryFailures >= 3 || failures >= 8 {
            changeMode(to: .manual, at: now)
        } else {
            motion.wait(at: now)
        }
    }

    private mutating func trackPosition(_ position: Position?) {
        // Bottom needs uninterrupted full readings. Stall detection can
        // still compare the last two readable values across a missing one.
        latestAutomaticPosition = position
        if position != bottomCandidate { bottomCandidate = nil }
        guard let value = position?.value, value.isFinite else { return }
        if let lastReadableValue, lastReadableValue != value {
            // Movement may be seen on a tick before the matching frame.
            // Do not start a new unchanged interval with that same batch.
            positionChanged = true
            stallStart = nil
        }
        lastReadableValue = value
    }

    private mutating func checkStall(observedAt: Duration, now: Duration) {
        guard let stallStart else {
            self.stallStart = observedAt
            return
        }
        if observedAt - stallStart >= .seconds(3) {
            changeMode(to: .manual, at: now)
            notice = .stalled
        }
    }

    mutating func streamEnded() {
        guard isCapturing else { return }
        endCapture(phase == .preparing ? .startFailed : .stopped(.interrupted))
    }

    mutating func beginOutput(_ output: Output) -> Bool {
        guard canOutput else { return false }
        endCapture(.generating(output))
        return true
    }

    mutating func completeOutput() -> Bool {
        guard case .generating = phase else { return false }
        phase = .completed
        return true
    }

    mutating func escape(at now: Duration) {
        if menuOpen { closeMenu(at: now) } else { cancel() }
    }

    mutating func cancel() {
        guard selectionLocked else { return }
        endCapture(.cancelled)
    }

    private mutating func endCapture(_ next: Phase) {
        phase = next
        pending = nil
        motion.reset()
        target = nil
        menuOpen = false
        needsRollback = false
        notice = nil
    }
}
