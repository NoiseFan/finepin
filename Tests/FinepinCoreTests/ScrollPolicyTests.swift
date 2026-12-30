import Foundation
import Testing
@testable import FinepinCore

struct ScrollPolicyTests {
    typealias Position = ScrollPolicy.Position
    private let bottom = Position(value: 1, maximum: 1)

    private func start(_ mode: ScrollMode = .automatic, height: Double = 32) -> ScrollPolicy {
        var policy = ScrollPolicy(heightInPoints: height, mode: mode)
        policy.acceptFirstFrame(at: .zero)
        return policy
    }

    // These helpers post a complete 32 pt selection batch through the public
    // gate. A blocked or oversized batch fails the fixture itself.
    private func postBatch(_ policy: inout ScrollPolicy, at start: Duration,
                           position: Position? = nil) throws -> Duration {
        var total = 0
        var tick = start
        while total < 4 {
            let due = policy.nextWheel(at: tick, targetIsCurrent: true, position: position)
            let wheel = try #require(due)
            try #require(wheel.points > 0)
            policy.didPost(wheel, at: tick)
            total += wheel.points
            tick += .milliseconds(17)
        }
        try #require(total == 4)
        return tick - .milliseconds(17)
    }

    @discardableResult
    private func observe(_ policy: inout ScrollPolicy, _ result: ScrollPolicy.Stitch,
                         at time: Duration, position: Position? = nil) throws -> Bool {
        let candidate = policy.beginMatch(observedAt: time, now: time, position: position)
        let match = try #require(candidate)
        return policy.resolve(result, for: match, at: time, manualPosition: position)
    }

    private func batch(_ policy: inout ScrollPolicy, _ result: ScrollPolicy.Stitch,
                       at time: Duration, position: Position? = nil) throws {
        let last = try postBatch(&policy, at: time - .milliseconds(200), position: position)
        try #require(last < time)
        try observe(&policy, result, at: time, position: position)
    }

    // SCROLL-12, 20, 21
    @Test func unusableHeightCannotStartOrIssueAnUnboundedWheel() {
        for height in [Double.infinity, .nan, .greatestFiniteMagnitude, -1, 0] {
            var policy = ScrollPolicy(heightInPoints: height, mode: .automatic)
            #expect(policy.acceptFirstFrame(at: .zero) == false)
            #expect(policy.phase == .startFailed && !policy.selectionLocked)
            #expect(policy.nextWheel(at: .zero, targetIsCurrent: true, position: nil) == nil)
        }
    }

    @Test func preparationLocksSizeAndGatesAllInputUntilFirstFrame() {
        var policy = ScrollPolicy(heightInPoints: 200, mode: .automatic)
        #expect(policy.selectionLocked && policy.isCapturing)
        #expect(policy.target == nil && !policy.canOutput && !policy.canToggle)
        policy.toggle(at: .zero)
        policy.openMenu(insideSelection: true, at: .zero)
        #expect(!policy.menuOpen)
        #expect(policy.nextWheel(at: .zero, targetIsCurrent: true, position: nil) == nil)
        #expect(policy.beginOutput(.copy) == false)
        #expect(policy.forwardManualWheel(insideSelection: true, vertical: true, at: .zero) == false)
        policy.streamEnded()
        policy.acceptFirstFrame(at: .seconds(1))
        #expect(policy.phase == .startFailed)
        #expect(!policy.selectionLocked && !policy.isCapturing && !policy.canOutput)
    }

    @Test func manualInputAndNonRepeatingTogglePreserveTheSession() throws {
        var policy = start(.manual)
        #expect(policy.forwardManualWheel(insideSelection: false, vertical: true, at: .zero) == false)
        #expect(policy.forwardManualWheel(insideSelection: true, vertical: false, at: .zero) == false)
        #expect(policy.forwardManualWheel(insideSelection: true, vertical: true, at: .zero) == true)
        let appended = try observe(&policy, .appended, at: .milliseconds(10))
        #expect(appended)
        policy.toggle(at: .milliseconds(20))
        policy.toggle(at: .milliseconds(30), isRepeat: true)
        #expect(policy.target != nil && policy.mode == .automatic)
        #expect(policy.forwardManualWheel(insideSelection: true, vertical: true, at: .seconds(1)) == false)
        policy.toggle(at: .seconds(2))
        #expect(policy.target == nil && policy.mode == .manual)
        #expect(policy.forwardManualWheel(insideSelection: true, vertical: true, at: .seconds(2)) == true)
        #expect(policy.selectionLocked && policy.canOutput)
    }

    // SCROLL-13
    @Test(arguments: [(32.0, 80.0), (401.0, 240.6), (1_500.0, 480.0)])
    func speedCapAndBatchBudgetUsePoints(height: Double, speed: Double) throws {
        var policy = start(height: height)
        let limit = Int(height * 0.15)
        var total = 0
        var count = 0
        var now = Duration.zero
        while total < limit {
            let due = policy.nextWheel(at: now, targetIsCurrent: true, position: nil)
            let wheel = try #require(due)
            try #require((1...8).contains(wheel.points))
            policy.didPost(wheel, at: now)
            policy.didPost(wheel, at: now)
            total += wheel.points
            count += 1
            #expect(total <= limit)
            #expect(abs(Double(total) - min(Double(limit), Double(count) * speed / 60)) <= 1)
            #expect(policy.nextWheel(at: now + .milliseconds(10), targetIsCurrent: true, position: nil) == nil)
            now += .nanoseconds(16_666_667)
        }
        #expect(total == limit)
        #expect(policy.nextWheel(at: now, targetIsCurrent: true, position: nil) == nil)
    }

    @Test(arguments: [24, 48])
    func fixedBarsLeaveAtLeastHalfOfTheMovingBodyForOverlap(barHeight: Int) throws {
        // At 1x, two 48 px bars leave a 48 px body and 24 px displacement
        // budget. Even a 20% batch would exceed that budget at 28 pt.
        var policy = start(height: 144)
        let bodyHeight = 144 - 2 * barHeight
        var total = 0
        for frame in 0..<60 {
            let tick = Duration.milliseconds(frame * 17)
            guard let wheel = policy.nextWheel(at: tick, targetIsCurrent: true, position: nil) else { break }
            total += wheel.points
            policy.didPost(wheel, at: tick)
        }
        #expect(total == 21)
        #expect(total <= bodyHeight / 2)
        #expect(policy.automaticObservationAfter != nil)
        try observe(&policy, .appended, at: .seconds(1))
        #expect(policy.nextWheel(at: .seconds(1), targetIsCurrent: true, position: nil) != nil)
    }

    @Test func requireFreshObservationAndNeverCatchUpAfterSlowMatch() throws {
        var policy = start()
        let last = try postBatch(&policy, at: .zero)
        let now = last + .milliseconds(100)
        #expect(policy.beginMatch(observedAt: last, now: now, position: nil) == nil)
        #expect(policy.beginMatch(observedAt: now + .seconds(1), now: now, position: nil) == nil)
        let candidate = policy.beginMatch(observedAt: now, now: now, position: nil)
        let match = try #require(candidate)
        let later = now + .milliseconds(600)
        #expect(policy.beginMatch(observedAt: later, now: later, position: nil) == nil)
        #expect(policy.nextWheel(at: later, targetIsCurrent: true, position: nil) == nil)
        #expect(policy.forwardManualWheel(insideSelection: true, vertical: true, at: later) == false)
        #expect(policy.resolve(.appended, for: match, at: later) == true)
        #expect(policy.resolve(.appended, for: match, at: later) == false)
        let next = policy.nextWheel(at: later, targetIsCurrent: true, position: nil)
        let step = try #require(next)
        #expect((1...2).contains(step.points))
        policy.didPost(step, at: later)
        #expect(policy.nextWheel(at: later, targetIsCurrent: true, position: nil) == nil)
    }

    @Test func twoSecondDeadlineRejectsLateFramesButNotAnInFlightMatch() throws {
        for deliver in [false, true] {
            var policy = start()
            let deadline = try postBatch(&policy, at: .zero) + .seconds(2)
            let before = deadline - .milliseconds(1)
            policy.checkTimeout(at: before)
            #expect(policy.phase == .capturing)
            if deliver {
                let candidate = policy.beginMatch(observedAt: before, now: before, position: nil)
                let match = try #require(candidate)
                let later = deadline + .seconds(3)
                policy.checkTimeout(at: later)
                #expect(policy.phase == .capturing)
                #expect(policy.resolve(.appended, for: match, at: later) == true)
            } else {
                #expect(policy.beginMatch(observedAt: before, now: deadline, position: nil) == nil)
                #expect(policy.phase == .stopped(.interrupted))
                #expect(!policy.isCapturing && policy.canOutput && !policy.canToggle)
            }
        }
    }

    // SCROLL-14
    @Test func startingAtBottomAvoidsBounceAndRequiresRepeatedStableEvidence() throws {
        var policy = start()
        #expect(policy.nextWheel(at: .zero, targetIsCurrent: true, position: bottom) == nil)
        try observe(&policy, .unchanged, at: .milliseconds(20), position: bottom)
        #expect(policy.phase == .capturing)
        #expect(policy.nextWheel(at: .milliseconds(30), targetIsCurrent: true, position: bottom) == nil)
        try observe(&policy, .unchanged, at: .milliseconds(40), position: bottom)
        #expect(policy.phase == .stopped(.bottom))
        #expect(policy.target == nil && policy.canOutput && !policy.canToggle)
        policy.toggle(at: .seconds(1))
        policy.openMenu(insideSelection: true, at: .seconds(1))
        #expect(!policy.menuOpen)
        #expect(policy.forwardManualWheel(insideSelection: true, vertical: true, at: .seconds(1)) == false)
        #expect(policy.beginOutput(.copy) == true)
    }

    @Test(arguments: [Position(value: 50, maximum: 100), Position(value: 100, maximum: 200),
                      Position(value: 100, maximum: nil), nil])
    func laterTickInvalidatesObsoleteBottomConfirmation(latest: Position?) throws {
        var policy = start()
        let end = Position(value: 100, maximum: 100)
        #expect(policy.nextWheel(at: .zero, targetIsCurrent: true, position: end) == nil)
        try observe(&policy, .unchanged, at: .seconds(1), position: end)
        let ticket = policy.beginMatch(observedAt: .seconds(2), now: .seconds(2), position: end)
        let match = try #require(ticket)
        #expect(policy.nextWheel(at: .milliseconds(2_100), targetIsCurrent: true, position: latest) == nil)
        policy.resolve(.unchanged, for: match, at: .milliseconds(2_200))
        #expect(policy.phase == .capturing)
        #expect(policy.nextWheel(at: .milliseconds(2_300), targetIsCurrent: true, position: latest) != nil)
    }

    @Test(arguments: [Position(value: 50, maximum: 100), Position(value: 100, maximum: 200),
                      Position(value: 100, maximum: nil), nil])
    func manualBottomMustStillBeCurrentWhenMatchCompletes(latest: Position?) throws {
        var policy = start(.manual)
        let end = Position(value: 100, maximum: 100)
        #expect(policy.forwardManualWheel(insideSelection: true, vertical: true, at: .zero) == true)
        try observe(&policy, .unchanged, at: .seconds(1), position: end)
        let ticket = policy.beginMatch(observedAt: .seconds(2), now: .seconds(2), position: end)
        let match = try #require(ticket)
        policy.resolve(.unchanged, for: match, at: .milliseconds(2_200), manualPosition: latest)
        try #require(policy.phase == .capturing)
        try observe(&policy, .unchanged, at: .seconds(3), position: end)
        #expect(policy.phase == .capturing)
        try observe(&policy, .unchanged, at: .seconds(4), position: end)
        #expect(policy.phase == .stopped(.bottom))
    }

    @Test func transientlyUnreadableMaximumBreaksConsecutiveAutomaticConfirmations() throws {
        var policy = start()
        #expect(policy.nextWheel(at: .zero, targetIsCurrent: true, position: bottom) == nil)
        try observe(&policy, .unchanged, at: .seconds(1), position: bottom)
        let partial = Position(value: 1, maximum: nil)
        #expect(policy.nextWheel(at: .milliseconds(1_100), targetIsCurrent: true, position: partial) == nil)
        try observe(&policy, .unchanged, at: .seconds(2), position: bottom)
        #expect(policy.phase == .capturing)
        try observe(&policy, .unchanged, at: .seconds(3), position: bottom)
        #expect(policy.phase == .stopped(.bottom))
    }

    @Test func bottomWaitsForRecoveryThenStableTailAndTakesPriorityOverStall() throws {
        var policy = start()
        for index in 1...3 { try batch(&policy, .unchanged, at: .seconds(index)) }
        _ = try postBatch(&policy, at: .milliseconds(3_800))
        try observe(&policy, .unchanged, at: .seconds(4), position: bottom)
        #expect(policy.mode == .automatic)
        try observe(&policy, .rejected, at: .milliseconds(4_100), position: bottom)
        #expect(policy.phase == .capturing)
        let accepted = try observe(&policy, .appended, at: .milliseconds(4_200), position: bottom)
        #expect(accepted && policy.phase == .capturing)
        try observe(&policy, .appended, at: .milliseconds(4_300), position: bottom)
        #expect(policy.phase == .capturing)
        try observe(&policy, .unchanged, at: .milliseconds(4_400), position: bottom)
        #expect(policy.phase == .stopped(.bottom))
        #expect(policy.takeNotice() == nil)
    }

    @Test func manualBottomRequiresActualInputReadableMaximumAndCurrentFrame() throws {
        var policy = start(.manual)
        try observe(&policy, .unchanged, at: .seconds(1), position: bottom)
        try observe(&policy, .unchanged, at: .seconds(2), position: bottom)
        #expect(policy.phase == .capturing)
        #expect(policy.forwardManualWheel(insideSelection: true, vertical: true, at: .seconds(3)) == true)
        try observe(&policy, .appended, at: .seconds(4), position: bottom)
        let pending = policy.beginMatch(observedAt: .seconds(5), now: .seconds(5), position: bottom)
        let old = try #require(pending)
        #expect(policy.forwardManualWheel(insideSelection: true, vertical: true, at: .seconds(6)) == true)
        policy.resolve(.unchanged, for: old, at: .seconds(7))
        #expect(policy.phase == .capturing)
        for (index, position) in [bottom, nil, bottom, Position(value: 1, maximum: nil), bottom].enumerated() {
            try observe(&policy, .unchanged, at: .seconds(8 + index), position: position)
            #expect(policy.phase == .capturing)
        }
        try observe(&policy, .unchanged, at: .seconds(13), position: bottom)
        #expect(policy.phase == .stopped(.bottom))
    }
}

// Automatic and manual recovery.
extension ScrollPolicyTests {
    // SCROLL-13, 21, 24
    @Test func menuInvalidatesOldMatchAndRetainsRetryWithoutPosting() throws {
        var policy = start()
        let last = try postBatch(&policy, at: .zero)
        #expect(policy.automaticObservationAfter == last)
        let ticket = policy.beginMatch(observedAt: .seconds(1), now: .seconds(1), position: nil)
        let old = try #require(ticket)
        #expect(policy.automaticObservationAfter == nil)
        policy.openMenu(insideSelection: true, at: .seconds(2))
        policy.escape(at: .seconds(5))
        #expect(policy.resolve(.appended, for: old, at: .seconds(5)) == false)
        #expect(policy.automaticObservationAfter == .seconds(5))
        try observe(&policy, .rejected, at: .seconds(6))
        policy.openMenu(insideSelection: true, at: .seconds(7))
        #expect(policy.automaticObservationAfter == nil)
        policy.escape(at: .seconds(11))
        #expect(policy.nextWheel(at: .seconds(11), targetIsCurrent: true, position: nil) == nil)
        try observe(&policy, .unchanged, at: .seconds(12))
        #expect(policy.automaticObservationAfter == nil)
        _ = try postBatch(&policy, at: .seconds(13))
    }

    @Test(arguments: [true, false])
    func menuOrQuickModeRoundTripKeepsPendingBudget(useMenu: Bool) throws {
        for complete in [true, false] {
            var policy = start()
            if complete {
                _ = try postBatch(&policy, at: .zero)
            } else {
                let due = policy.nextWheel(at: .zero, targetIsCurrent: true, position: nil)
                let first = try #require(due)
                policy.didPost(first, at: .zero)
            }
            if useMenu {
                policy.openMenu(insideSelection: true, at: .milliseconds(200))
                policy.closeMenu(at: .milliseconds(300))
            } else {
                policy.toggle(at: .milliseconds(200))
                policy.toggle(at: .milliseconds(300))
            }
            #expect(policy.mode == .automatic)
            #expect(policy.nextWheel(at: .milliseconds(400), targetIsCurrent: true, position: nil) == nil)
            #expect(policy.beginMatch(observedAt: .milliseconds(250), now: .milliseconds(400), position: nil) == nil)
            try observe(&policy, .unchanged, at: .milliseconds(500))
            #expect(policy.nextWheel(at: .milliseconds(600), targetIsCurrent: true, position: nil) != nil)
        }
    }

    @Test func sixtyHertzTimerWithJitterDoesNotLoseEveryOtherTick() throws {
        var policy = start(height: 3_200)
        var distance = 0
        for frame in 0..<60 {
            let tick = Duration.nanoseconds(16_666_667 * frame) + .milliseconds(frame % 2 * 2)
            let due = policy.nextWheel(at: tick, targetIsCurrent: true, position: nil)
            let wheel = try #require(due)
            distance += wheel.points
            policy.didPost(wheel, at: tick + .milliseconds(3))
            #expect(policy.nextWheel(at: tick + .milliseconds(7), targetIsCurrent: true, position: nil) == nil)
        }
        #expect(distance == 480)
    }

    // SCROLL-15, 17
    @Test func threeFailedRetriesFreezeUntilRollbackAndRejectAmbiguousSeams() throws {
        var policy = start()
        try batch(&policy, .rejected, at: .seconds(1))
        for attempt in 1...3 {
            #expect(policy.mode == .automatic && policy.canOutput && !policy.needsRollback)
            let time = Duration.seconds(1 + attempt)
            #expect(policy.nextWheel(at: time, targetIsCurrent: true, position: nil) == nil)
            let changed = try observe(&policy, .rejected, at: time)
            #expect(!changed)
        }
        #expect(policy.mode == .manual && policy.needsRollback && policy.isCapturing)
        policy.toggle(at: .seconds(5))
        policy.openMenu(insideSelection: true, at: .seconds(5))
        #expect(policy.canSelect(.manual) && !policy.canSelect(.automatic))
        policy.closeMenu(selecting: .automatic, at: .seconds(5))
        #expect(policy.mode == .manual && policy.menuOpen)
        policy.escape(at: .seconds(6))
        #expect(policy.forwardManualWheel(insideSelection: true, vertical: true, at: .seconds(7)) == true)
        let rolledBack = try observe(&policy, .unchanged, at: .seconds(8))
        #expect(!rolledBack && !policy.needsRollback && policy.canToggle)
        policy.toggle(at: .seconds(9))
        try batch(&policy, .appended, at: .seconds(10))
        #expect(policy.mode == .automatic)
    }

    @Test func onlyRejectionsCountTowardEightAndAppendResetsBothLimits() throws {
        var policy = start()
        for second in 1...7 {
            try batch(&policy, .rejected, at: .seconds(second))
            try observe(&policy, .unchanged, at: .seconds(second) + .milliseconds(100))
        }
        var recovered = policy
        try batch(&policy, .rejected, at: .seconds(8))
        #expect(policy.mode == .manual && policy.needsRollback)
        try batch(&recovered, .appended, at: .seconds(8))
        try batch(&recovered, .rejected, at: .seconds(9))
        try observe(&recovered, .rejected, at: .milliseconds(9_100))
        try observe(&recovered, .rejected, at: .milliseconds(9_200))
        try observe(&recovered, .appended, at: .milliseconds(9_300))
        try batch(&recovered, .rejected, at: .seconds(10))
        try observe(&recovered, .rejected, at: .milliseconds(10_100))
        #expect(recovered.mode == .automatic)
        recovered.toggle(at: .seconds(11))
        #expect(recovered.mode == .manual && recovered.needsRollback)
        #expect(recovered.forwardManualWheel(insideSelection: true, vertical: true, at: .seconds(11)) == true)
    }

    // SCROLL-05, 15, 17
    @Test(arguments: ScrollMode.allCases,
          [ScrollPolicy.Stitch.appended, .appendedAtLimit, .imageLimit, .rejected])
    func rollbackRequiresTheReliableReferenceBeforeAcceptingNewContent(
        initial: ScrollMode, candidate: ScrollPolicy.Stitch
    ) throws {
        var policy = start(initial)
        if initial == .automatic {
            try batch(&policy, .rejected, at: .seconds(1))
            for second in 2...4 { try observe(&policy, .rejected, at: .seconds(second)) }
        } else {
            let changed = try observe(&policy, .rejected, at: .seconds(4))
            #expect(!changed)
        }
        try #require(policy.mode == .manual && policy.needsRollback)
        #expect(policy.forwardManualWheel(insideSelection: true, vertical: true, at: .seconds(5)) == true)
        let committed = try observe(&policy, candidate, at: .seconds(6), position: bottom)
        #expect(!committed)
        #expect(policy.phase == .capturing && policy.needsRollback)
        #expect(policy.canOutput && !policy.canToggle)
        var output = policy
        #expect(output.beginOutput(.editor) == true)
        var cancelled = policy
        cancelled.cancel()
        #expect(cancelled.phase == .cancelled && !cancelled.canOutput)
        try #require(policy.isCapturing)
        let returned = try observe(&policy, .unchanged, at: .seconds(7))
        #expect(!returned && !policy.needsRollback && policy.canToggle)
        let accepted = try observe(&policy, .appended, at: .seconds(8))
        #expect(accepted)
    }
}

extension ScrollPolicyTests {
    // SCROLL-16, 20
    @Test func streamLossKeepsLastPreviewAndRejectsInFlightChanges() throws {
        var policy = start(.manual)
        let ticket = policy.beginMatch(observedAt: .seconds(1), now: .seconds(1), position: nil)
        let old = try #require(ticket)
        policy.streamEnded()
        #expect(policy.resolve(.appended, for: old, at: .seconds(2)) == false)
        #expect(policy.phase == .stopped(.interrupted) && policy.selectionLocked)
        #expect(!policy.canToggle && !policy.isCapturing)
        #expect(policy.forwardManualWheel(insideSelection: true, vertical: true, at: .seconds(2)) == false)
        #expect(policy.beginOutput(.save) == true)
    }

    @Test(arguments: [ScrollPolicy.Output.copy, .save, .editor])
    func outputIsSingleShotAndLateCallbacksCannotReplaceTheSnapshot(output: ScrollPolicy.Output) throws {
        var policy = start()
        _ = try postBatch(&policy, at: .zero)
        let ticket = policy.beginMatch(observedAt: .seconds(1), now: .seconds(1), position: nil)
        let old = try #require(ticket)
        #expect(policy.beginOutput(output) == true)
        #expect(policy.phase == .generating(output) && policy.selectionLocked)
        #expect(policy.beginOutput(.copy) == false)
        #expect(policy.target == nil && !policy.isCapturing && !policy.canToggle)
        #expect(policy.resolve(.appended, for: old, at: .seconds(2)) == false)
        policy.openMenu(insideSelection: true, at: .seconds(2))
        #expect(!policy.menuOpen)
        policy.streamEnded()
        var cancelled = policy
        cancelled.escape(at: .seconds(2))
        #expect(cancelled.completeOutput() == false)
        #expect(cancelled.phase == .cancelled && !cancelled.selectionLocked)
        #expect(policy.completeOutput() == true)
        #expect(policy.completeOutput() == false)
        policy.cancel()
        #expect(policy.phase == .completed && !policy.selectionLocked)
    }

    @Test func cancellationDuringStartupAndMatchingInvalidatesOldCallbacks() throws {
        var policy = ScrollPolicy(heightInPoints: 100, mode: .automatic)
        policy.cancel()
        #expect(policy.acceptFirstFrame(at: .seconds(1)) == false)
        #expect(policy.phase == .cancelled && !policy.isCapturing)
        policy = start()
        _ = try postBatch(&policy, at: .zero)
        let ticket = policy.beginMatch(observedAt: .seconds(1), now: .seconds(1), position: nil)
        let old = try #require(ticket)
        policy.escape(at: .seconds(1))
        #expect(policy.target == nil && !policy.canOutput)
        #expect(policy.resolve(.appended, for: old, at: .seconds(2)) == false)
        var fresh = start(.manual)
        let newTicket = fresh.beginMatch(observedAt: .seconds(1), now: .seconds(1), position: nil)
        let current = try #require(newTicket)
        #expect(fresh.resolve(.appended, for: old, at: .seconds(2)) == false)
        #expect(fresh.resolve(.appended, for: current, at: .seconds(2)) == true)
    }

    @Test func imageLimitCommitsExactlyFittingFrameButNeverAnOverflow() throws {
        var full = ScrollPolicy(heightInPoints: 500, mode: .automatic)
        #expect(full.acceptFirstFrame(at: .zero, atLimit: true) == true)
        #expect(full.phase == .stopped(.imageLimit) && full.target == nil && full.canOutput)
        for result in [ScrollPolicy.Stitch.appendedAtLimit, .imageLimit] {
            var policy = start()
            _ = try postBatch(&policy, at: .zero)
            let commit = try observe(&policy, result, at: .seconds(1))
            #expect(commit == (result == .appendedAtLimit))
            #expect(policy.phase == .stopped(.imageLimit) && policy.canOutput)
            #expect(policy.nextWheel(at: .seconds(2), targetIsCurrent: true, position: nil) == nil)
            #expect(!policy.canToggle && !policy.isCapturing)
            policy.openMenu(insideSelection: true, at: .seconds(2))
            #expect(!policy.menuOpen)
        }
    }

    // SCROLL-18
    @Test func isolatedPreferencesSurviveReopeningAndIgnoreSessionChanges() throws {
        let suite = "dev.finepin.test.scroll.\(UUID())"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let prefs = ScrollPreferences(store)
        #expect(ScrollMode.allCases == [.manual, .automatic])
        #expect(prefs.mode == .manual)
        store.set("unknown", forKey: "capture.scroll.mode")
        #expect(prefs.mode == .manual)
        prefs.mode = .automatic
        let reopened = ScrollPreferences(try #require(UserDefaults(suiteName: suite)))
        #expect(reopened.mode == .automatic)
        var first = start(reopened.mode)
        first.toggle(at: .seconds(1))
        first.cancel()
        var second = start(reopened.mode)
        for index in 1...4 { try batch(&second, .unchanged, at: .seconds(index)) }
        #expect(second.mode == .manual && prefs.mode == .automatic)
        reopened.mode = .manual
        #expect(start(prefs.mode).target == nil)
    }

    // SCROLL-19
    @Test func lostTargetStopsEvenWhileMatchingAndReentryLocksANewTarget() throws {
        var policy = start()
        let target = try #require(policy.target)
        _ = try postBatch(&policy, at: .zero)
        let ticket = policy.beginMatch(observedAt: .seconds(1), now: .seconds(1), position: nil)
        let old = try #require(ticket)
        #expect(policy.nextWheel(at: .seconds(1), targetIsCurrent: false, position: nil) == nil)
        #expect(policy.resolve(.appended, for: old, at: .seconds(1)) == false)
        #expect(policy.mode == .manual && policy.target == nil && policy.canOutput)
        #expect(policy.takeNotice() == .targetLeft)
        #expect(policy.takeNotice() == nil)
        policy.toggle(at: .seconds(2))
        let next = try #require(policy.target)
        #expect(next !== target)
        policy.targetLeft(target, at: .seconds(2))
        #expect(policy.mode == .automatic)
        try observe(&policy, .unchanged, at: .milliseconds(2_100))
        #expect(policy.nextWheel(at: .milliseconds(2_200), targetIsCurrent: true, position: nil) != nil)
    }

    // SCROLL-21
    @Test func insideMenuHandlesCurrentChoiceSwitchAndEscapeLocally() throws {
        var policy = start(.manual)
        policy.openMenu(insideSelection: false, at: .zero)
        #expect(!policy.menuOpen)
        policy.openMenu(insideSelection: true, at: .zero)
        #expect(policy.canSelect(.manual) && policy.canSelect(.automatic))
        #expect(!policy.canOutput && !policy.canToggle)
        #expect(policy.forwardManualWheel(insideSelection: true, vertical: true, at: .zero) == false)
        policy.closeMenu(selecting: .automatic, at: .seconds(1))
        let target = try #require(policy.target)
        policy.openMenu(insideSelection: true, at: .seconds(2))
        policy.closeMenu(selecting: .automatic, at: .seconds(3))
        #expect(policy.target === target && !policy.menuOpen)
        policy.openMenu(insideSelection: true, at: .seconds(4))
        policy.escape(at: .seconds(5))
        #expect(policy.target === target && policy.isCapturing)
        policy.openMenu(insideSelection: true, at: .seconds(6))
        policy.closeMenu(selecting: .manual, at: .seconds(7))
        #expect(policy.target == nil && policy.mode == .manual)
        policy.escape(at: .seconds(8))
        #expect(policy.phase == .cancelled)
    }
}

extension ScrollPolicyTests {
    // SCROLL-22, 23
    @Test(arguments: [nil, Position(value: 0.4, maximum: 1)])
    func unchangedBatchesRequireThreeSecondsThenNotifyOnceAndAllowManualInput(position: Position?) throws {
        var policy = start()
        for tick in [500, 1_000, 1_500, 2_000, 2_500, 3_000, 3_200] {
            try batch(&policy, .unchanged, at: .milliseconds(tick), position: position)
            #expect(policy.mode == .automatic)
        }
        policy.checkTimeout(at: .milliseconds(3_300))
        #expect(policy.takeNotice() == nil)
        try batch(&policy, .unchanged, at: .milliseconds(3_500), position: position)
        #expect(policy.takeNotice() == .stalled)
        #expect(policy.mode == .manual && !policy.needsRollback && policy.canOutput)
        #expect(policy.nextWheel(at: .seconds(8), targetIsCurrent: true, position: nil) == nil)
        try observe(&policy, .unchanged, at: .seconds(9))
        #expect(policy.takeNotice() == nil)
        #expect(policy.forwardManualWheel(insideSelection: true, vertical: true, at: .seconds(9)) == true)
        policy.toggle(at: .seconds(10))
        for index in 11...14 { try batch(&policy, .unchanged, at: .seconds(index)) }
        #expect(policy.takeNotice() == .stalled)
        #expect(policy.beginOutput(.copy) == true)
    }

    @Test func movingPositionOrAcceptedAppendResetsUnchangedClockEvenOnFlatColor() throws {
        var policy = start()
        for index in 1...12 {
            try batch(&policy, .unchanged, at: .seconds(index), position: Position(value: Double(index), maximum: nil))
        }
        for index in 13...15 { try batch(&policy, .unchanged, at: .seconds(index)) }
        try batch(&policy, .appended, at: .seconds(16))
        for index in 17...19 { try batch(&policy, .unchanged, at: .seconds(index)) }
        _ = try postBatch(&policy, at: .milliseconds(19_800))
        try observe(&policy, .unchanged, at: .seconds(20), position: Position(value: 13, maximum: 20))
        #expect(policy.mode == .automatic)
        #expect(policy.takeNotice() == nil)
    }

    @Test(arguments: [true, false])
    func movementWhileWaitingOrMatchingSurvivesUnreadableFramePosition(duringMatch: Bool) throws {
        var policy = start()
        let initial = Position(value: 0, maximum: 1)
        for index in 1...3 { try batch(&policy, .unchanged, at: .seconds(index), position: initial) }
        _ = try postBatch(&policy, at: .milliseconds(3_800), position: initial)
        let moved = Position(value: 0.5, maximum: 1)
        if !duringMatch {
            #expect(policy.nextWheel(at: .milliseconds(3_990), targetIsCurrent: true, position: moved) == nil)
        }
        let ticket = policy.beginMatch(observedAt: .seconds(4), now: .seconds(4), position: nil)
        let match = try #require(ticket)
        if duringMatch {
            #expect(policy.nextWheel(at: .milliseconds(4_010), targetIsCurrent: true, position: moved) == nil)
        }
        policy.resolve(.unchanged, for: match, at: .milliseconds(4_020))
        #expect(policy.mode == .automatic)
        #expect(policy.takeNotice() == nil)
        try #require(policy.mode == .automatic)
        for index in 5...7 { try batch(&policy, .unchanged, at: .seconds(index)) }
        #expect(policy.mode == .automatic)
        try batch(&policy, .unchanged, at: .seconds(8))
        #expect(policy.takeNotice() == .stalled)
    }

    @Test func proposedInputAndInPlaceRecoveryDoNotStartStallTimer() throws {
        var policy = start()
        let due = policy.nextWheel(at: .zero, targetIsCurrent: true, position: nil)
        let unposted = try #require(due)
        policy.checkTimeout(at: .seconds(5))
        #expect(policy.beginMatch(observedAt: .seconds(5), now: .seconds(5), position: nil) == nil)
        policy.openMenu(insideSelection: true, at: .seconds(6))
        policy.closeMenu(at: .seconds(7))
        policy.didPost(unposted, at: .seconds(7))
        for index in 8...13 {
            try batch(&policy, .rejected, at: .seconds(index))
            try observe(&policy, .unchanged, at: .seconds(index) + .milliseconds(100))
        }
        try batch(&policy, .unchanged, at: .seconds(14))
        #expect(policy.mode == .automatic && policy.canOutput)
        #expect(policy.takeNotice() == nil)
    }

    // SCROLL-24
    @Test func menuSuspendsTimeoutAndRestartsStallOnlyAfterFreshDelivery() throws {
        var policy = start()
        for index in 1...3 { try batch(&policy, .unchanged, at: .seconds(index)) }
        _ = try postBatch(&policy, at: .milliseconds(3_100))
        policy.openMenu(insideSelection: true, at: .milliseconds(3_300))
        policy.checkTimeout(at: .seconds(7))
        #expect(policy.nextWheel(at: .seconds(7), targetIsCurrent: true, position: nil) == nil)
        #expect(policy.beginMatch(observedAt: .seconds(7), now: .seconds(7), position: nil) == nil)
        #expect(policy.takeNotice() == nil)
        policy.escape(at: .milliseconds(7_300))
        try observe(&policy, .unchanged, at: .milliseconds(7_400))
        for tick in [8_000, 9_000, 10_000, 10_600] {
            try batch(&policy, .unchanged, at: .milliseconds(tick))
            #expect(policy.mode == .automatic)
        }
        try batch(&policy, .unchanged, at: .seconds(11))
        #expect(policy.takeNotice() == .stalled)
        #expect(policy.mode == .manual)
    }
}
