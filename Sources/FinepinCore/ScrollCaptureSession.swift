import CoreGraphics
import Foundation

protocol ScrollCaptureSessionMatching: Sendable {
    func match(_ image: CGImage, against previous: ScrollStitchSnapshot?) async -> ScrollStitchResult
}

extension ScrollStitcher: ScrollCaptureSessionMatching {}

/// Single-use owner. The UI supplies the adapters for the same locked source,
/// consumes presentation changes on the main actor and owns the output action.
@MainActor
final class ScrollCaptureSession {
    private enum Sample {
        case regular
        case boundary
        case closing
    }

    struct State: Equatable {
        let phase: ScrollPolicy.Phase
        let mode: ScrollMode
        let menuOpen: Bool
        let needsRollback: Bool
        let canToggle: Bool
        let canOutput: Bool
        let pixelSize: CGSize?
    }

    enum Event {
        /// Read preview together with state. A notice is delivered once.
        case changed(State, ScrollPolicy.Notice?)
        /// A nil image reports a rendering failure. No external I/O occurs here.
        case output(ScrollPolicy.Output, CGImage?)
    }

    let source: PinSource
    private let stream: ScrollStream
    private let wheel: ScrollWheel
    private let clock: ScrollCaptureSessionClock
    private let matcher: any ScrollCaptureSessionMatching
    private let samePixels: @Sendable (CGImage, CGImage) async -> Bool
    private let previewBound: Int
    private let positions: ScrollCaptureSessionPositions
    private var policy: ScrollPolicy
    private var boundTarget: ScrollPolicy.Target?
    private var hasManualInput = false
    private var waitingForInput = false
    private var deadline: Duration?
    private var started = false
    private var timer: Task<Void, Never>?
    private var matching: Task<Void, Never>?
    private var generating: Task<Void, Never>?
    private var queued: ScrollStreamObservation?
    private var snapshot: ScrollStitchSnapshot?
    private weak var reference: CGImage?
    private var published: State?

    private(set) var preview: CGImage?
    var onEvent: ((ScrollCaptureSession, Event) -> Void)?

    var state: State {
        State(phase: policy.phase, mode: policy.mode, menuOpen: policy.menuOpen,
              needsRollback: policy.needsRollback, canToggle: policy.canToggle,
              canOutput: policy.canOutput, pixelSize: snapshot.map { CGSize(width: $0.width, height: $0.height) })
    }

    init(source: PinSource, mode: ScrollMode, stream: ScrollStream, wheel: ScrollWheel,
         clock: ScrollCaptureSessionClock = .live, matcher: any ScrollCaptureSessionMatching = ScrollStitcher(),
         previewBound: Int = 1_024,
         samePixels: @escaping @Sendable (CGImage, CGImage) async -> Bool = ScrollCaptureSession.identical) {
        self.source = source
        self.stream = stream
        self.wheel = wheel
        self.clock = clock
        positions = ScrollCaptureSessionPositions(clock: clock)
        self.matcher = matcher
        self.previewBound = previewBound
        self.samePixels = samePixels
        policy = ScrollPolicy(heightInPoints: source.sourceRect.height, mode: mode)
    }

    func start(firstFrameTimeout: Duration = .seconds(5)) {
        guard !started, policy.phase != .cancelled else { return }
        started = true
        guard source.selection.width >= 32, source.selection.height >= 32,
              policy.isCapturing, firstFrameTimeout > .zero else { interrupt(); return }
        deadline = clock.now() + firstFrameTimeout
        timer = clock.schedule { [weak self] in self?.tick() }
        publish()
        guard policy.isCapturing else { return }
        stream.start { [weak self] observation in
            guard let self, policy.isCapturing else { return }
            guard let observation else { interrupt(); return }
            receive(observation)
        }
    }

    @discardableResult
    func forwardManual(at point: CGPoint, delta: ScrollWheelDelta) -> ScrollWheel.Result {
        guard policy.phase == .capturing, policy.mode == .manual, !policy.menuOpen,
              stream.validateSource() else { return .ignored }
        let result = wheel.forwardManual(at: point, delta: delta)
        // Only a successful nonzero in-bounds delivery can seed a bottom probe.
        if result == .posted, delta.hasMovement {
            let now = clock.now()
            hasManualInput = policy.forwardManualWheel(insideSelection: true, vertical: true, at: now)
            waitingForInput = false
            positions.reset()
            positions.poll(wheel, at: now)
        }
        return result
    }

    func toggle(isRepeat: Bool = false) {
        guard policy.canToggle, !isRepeat, stream.validateSource() else { return }
        policy.toggle(at: clock.now())
        publish()
    }

    @discardableResult
    func openMenu(insideSelection: Bool) -> Bool {
        guard policy.openMenu(insideSelection: insideSelection, at: clock.now()) else { return false }
        discardMatch()
        positions.reset()
        publish()
        return true
    }

    func canSelect(_ mode: ScrollMode) -> Bool { policy.canSelect(mode) }

    func closeMenu(selecting mode: ScrollMode? = nil) {
        guard policy.menuOpen else { return }
        policy.closeMenu(selecting: mode, at: clock.now())
        publish()
    }

    func escape() {
        if policy.menuOpen { closeMenu() } else { cancel() }
    }

    func cancel() {
        guard policy.selectionLocked else { return }
        policy.cancel()
        generating?.cancel()
        generating = nil
        snapshot = nil
        preview = nil
        publish()
    }

    @discardableResult
    func output(_ action: ScrollPolicy.Output) -> Bool {
        guard let snapshot, policy.beginOutput(action) else { return false }
        publish()
        guard policy.phase == .generating(action) else { return false }
        generating = Task { [weak self] in
            let image = await snapshot.makeImage()
            guard !Task.isCancelled, let self, policy.completeOutput() else { return }
            generating = nil
            self.snapshot = nil
            preview = nil
            let notify = onEvent
            onEvent = nil
            notify?(self, .output(action, image))
        }
        return true
    }

    private func tick() {
        guard let now = validate(), policy.phase == .capturing, !policy.menuOpen else { return }
        if boundTarget != nil || hasManualInput { positions.poll(wheel, at: now) }
        if let target = boundTarget, !positions.awaitingFirst(at: now),
           let proposal = policy.nextWheel(at: now, targetIsCurrent: true, position: positions.latest(at: now)) {
            if wheel.sendAutomatic(points: proposal.points) == .posted {
                policy.didPost(proposal, at: clock.now())
            } else {
                policy.targetLeft(target, at: clock.now())
                publish()
                return
            }
        }
        pump()
    }

    /// Validate on silent ticks and immediately before publishing any pixels.
    /// validateSource() also calls back synchronously on source loss.
    private func validate() -> Duration? {
        guard policy.isCapturing, stream.validateSource() else { return nil }
        let now = clock.now()
        if let deadline, now >= deadline { interrupt(); return nil }
        if let target = boundTarget, !wheel.isAutomaticTargetCurrent() {
            policy.targetLeft(target, at: now)
            publish()
            return nil
        }
        policy.checkTimeout(at: now)
        if !policy.isCapturing { publish(); return nil }
        return now
    }

    private func receive(_ observation: ScrollStreamObservation) {
        guard !policy.menuOpen, !waitingForInput, observation.time <= clock.now() else { return }
        if policy.phase == .preparing {
            guard observation.kind == .complete else { return }
        } else if policy.mode == .automatic {
            // A late page update may overtake an unchanged match. It can
            // invalidate that result, but can never pay for the next batch.
            if matching != nil {
                if observation.kind == .complete { queued = observation }
                return
            }
            guard let after = policy.automaticObservationAfter, observation.time > after else { return }
            // A genuinely new idle confirms the feed's latest captured pixels,
            // never the stitcher's reference or a timer-generated observation.
            if observation.kind == .idle, observation.time - after < .milliseconds(50) { return }
        }
        queued = observation
        pump()
    }

    private func pump() {
        guard matching == nil, let item = queued, let now = validate() else { return }
        let first = policy.phase == .preparing
        let after = policy.automaticObservationAfter
        let carry = boundTarget != nil && (after.map { item.time <= $0 } ?? true)
        if !carry, let after, now - after < .milliseconds(50) { return }
        // A fresh physical gesture changes the AX focus. Waiting for that
        // read before every manual match would starve continuous input.
        if boundTarget != nil, positions.awaitingFirst(at: now) { return }
        queued = nil
        if carry {
            if let ticket = policy.beginCarriedMatch(observedAt: item.time, now: now) {
                match(item, ticket: ticket, position: nil, sample: .boundary)
            }
            return
        }
        let position = positions.latest(at: now)
        let ticket = first ? nil : policy.beginMatch(observedAt: item.time, now: now, position: position)
        guard first || ticket != nil else { return }
        match(item, ticket: ticket, position: position)
    }

    private func match(_ item: ScrollStreamObservation, ticket: ScrollPolicy.Match?, position: ScrollPolicy.Position?,
                       sample: Sample = .regular) {
        let confirmedReference = item.kind == .idle && item.image === reference
        matching = Task { [weak self, matcher, snapshot, previewBound, positions, wheel, clock, samePixels] in
            let result = confirmedReference ? .unchanged : await matcher.match(item.image, against: snapshot)
            guard !Task.isCancelled else { return }
            var thumbnail: CGImage?
            if case .accepted(let candidate) = result {
                thumbnail = await candidate.makeImage(maxPixelSize: previewBound)
            }
            guard !Task.isCancelled else { return }
            let confirmation: ScrollPolicy.Position?
            if position?.proposesBottom == true {
                confirmation = await positions.recheck(wheel, at: clock.now())
            } else {
                confirmation = positions.latest(at: clock.now())
            }
            guard !Task.isCancelled else { return }
            // Freeze the batch at the newest sample after at most two
            // comparisons. A slower consumer must never wait for silence.
            if sample == .regular, case .unchanged = result {
                for _ in 0..<2 {
                    guard let candidate = self?.queued,
                          await samePixels(item.image, candidate.image), !Task.isCancelled else { break }
                    if self?.queued?.displayTime == candidate.displayTime {
                        self?.queued = nil
                        break
                    }
                }
            }
            guard !Task.isCancelled else { return }
            self?.commit(result, thumbnail: thumbnail, ticket: ticket, item: item,
                         confirmation: confirmation, sample: sample)
        }
    }

    nonisolated static func identical(_ lhs: CGImage, _ rhs: CGImage) async -> Bool {
        pixelsEqual(lhs, rhs)
    }

    private nonisolated static func pixelsEqual(_ lhs: CGImage, _ rhs: CGImage) -> Bool {
        if lhs === rhs { return true }
        guard lhs.width == rhs.width, lhs.height == rhs.height, !Task.isCancelled else { return false }
        let width = lhs.width
        let height = lhs.height
        // Compare in the same color space and byte layout as the stitcher,
        // without building row indexes just to establish equality.
        func decode(_ image: CGImage) -> CGContext? {
            guard let context = ScrollStitchFrame.bitmap(width: width, height: height) else { return nil }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return context
        }
        guard let first = decode(lhs), !Task.isCancelled, let second = decode(rhs) else { return false }
        return withExtendedLifetime((first, second)) {
            guard let a = first.data, let b = second.data else { return false }
            return memcmp(a, b, width * height * 4) == 0
        }
    }

    private func commit(_ result: ScrollStitchResult, thumbnail: CGImage?, ticket: ScrollPolicy.Match?,
                        item: ScrollStreamObservation, confirmation: ScrollPolicy.Position?,
                        sample: Sample) {
        matching = nil
        guard let now = validate() else { return }
        if case .accepted = result, thumbnail == nil { interrupt(); return }
        if let ticket {
            // Pixel comparison may have overlapped a newer AX poll.
            let latest = positions.latest(at: now)
            let position = confirmation == latest ? confirmation : nil
            if boundTarget != nil {
                // The pending ticket prevents a post while recording the
                // latest position for this decision.
                _ = policy.nextWheel(at: now, targetIsCurrent: true, position: latest)
            }
            if let newer = queued, boundTarget != nil || position?.proposesBottom == true,
               let nextSample = successor(after: result.disposition, sample: sample, ticket: ticket,
                                          current: item.image, queued: newer.image, at: now, position: position),
               let next = policy.advance(ticket, past: result.disposition, to: newer.time,
                                         now: now, position: position) {
                queued = nil
                if case .accepted(let candidate) = result {
                    snapshot = candidate
                    preview = thumbnail
                }
                if result.disposition != .rejected { reference = item.image }
                match(newer, ticket: next, position: position, sample: nextSample)
                publish()
                return
            }
            let accepted = policy.resolve(result.disposition, for: ticket, at: now, manualPosition: position)
            if accepted || result.disposition == .unchanged { reference = item.image }
            if accepted, case .accepted(let candidate) = result {
                snapshot = candidate
                preview = thumbnail
            }
        } else {
            guard case .accepted(let candidate) = result,
                  policy.acceptFirstFrame(at: item.time, atLimit: candidate.atLimit) else { interrupt(); return }
            reference = item.image
            deadline = nil
            snapshot = candidate
            preview = thumbnail
        }
        publish()
        // Carry one late observation immediately. A further arrival waits
        // for the following tick, giving delivery a chance to progress.
        if ticket?.carried != true || result.disposition != .unchanged { pump() }
    }

    /// Usually a late frame can move into the next batch. At bottom or
    /// stall there may be no next batch, so check before closing the gate.
    private func successor(after result: ScrollPolicy.Stitch, sample: Sample, ticket: ScrollPolicy.Match,
                           current: CGImage, queued: CGImage, at now: Duration,
                           position: ScrollPolicy.Position?) -> Sample? {
        if result == .rejected { return .regular }
        guard !ticket.carried else { return nil }
        guard result == .unchanged else { return .regular }
        switch sample {
        case .regular:
            return .boundary
        case .boundary, .closing:
            var proposed = policy
            proposed.resolve(.unchanged, for: ticket, at: now, manualPosition: position)
            guard proposed.mode != policy.mode || proposed.phase != policy.phase else { return nil }
            // Only a pending stop overtaken during its own final match
            // pays for a synchronous comparison. No await can replace the
            // checked slot between this decision and policy.resolve.
            if sample == .closing, Self.pixelsEqual(current, queued) { return nil }
            return .closing
        }
    }

    private func discardMatch() {
        matching?.cancel()
        matching = nil
        queued = nil
    }

    private func interrupt() {
        policy.streamEnded()
        publish()
    }

    private func publish() {
        if !policy.isCapturing {
            timer?.cancel()
            timer = nil
            discardMatch()
            positions.reset()
            boundTarget = nil
            wheel.stop()
            stream.stop()
        } else if boundTarget !== policy.target {
            discardMatch()
            positions.reset()
            hasManualInput = false
            waitingForInput = false
            wheel.unlockAutomatic()
            boundTarget = policy.target
            if let target = boundTarget {
                if wheel.lockAutomatic() {
                    positions.poll(wheel, at: clock.now())
                } else {
                    policy.targetLeft(target, at: clock.now())
                    boundTarget = nil
                }
            }
        }
        let notice = policy.takeNotice()
        if notice == .targetLeft { waitingForInput = true }
        let current = state
        guard published != current || notice != nil else { return }
        published = current
        let notify = onEvent
        if !policy.selectionLocked { onEvent = nil }
        notify?(self, .changed(current, notice))
    }

    deinit {
        timer?.cancel()
        matching?.cancel()
        generating?.cancel()
        Task { @MainActor [positions, stream, wheel] in
            positions.reset()
            wheel.stop()
            stream.stop()
        }
    }
}

private extension ScrollPolicy.Position {
    var proposesBottom: Bool {
        guard let maximum, maximum.isFinite, maximum > 0 else { return false }
        return value.isFinite && value >= maximum
    }
}

private extension ScrollStitchResult {
    var disposition: ScrollPolicy.Stitch {
        switch self {
        case .accepted(let candidate): candidate.atLimit ? .appendedAtLimit : .appended
        case .unchanged: .unchanged
        case .rejected: .rejected
        case .imageLimit: .imageLimit
        }
    }
}
