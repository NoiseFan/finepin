import Testing
@testable import FinepinCore

struct NumberDraftTests {
    @Test func rejectionAndConfirmation() {
        var draft = NumberDraft(value: 4, range: 1...9999)
        for invalid in ["12px", "-12", "1.2.3", "1 ", "1,2", "１。２", "2\n"] {
            let accepted = draft.edit(invalid)
            #expect(!accepted && draft.text == "4" && draft.value == 4)
        }
        draft.edit("００１２.９８７")
        #expect(draft.text == "0012.987")
        let first = draft.confirm(final: false)
        let repeated = draft.confirm()
        #expect(first == 12 && repeated == nil && draft.text == "12")
        draft.edit("9999.999")
        let maximum = draft.confirm()
        #expect(maximum == 9999)
        draft.edit("0009999")
        let equal = draft.confirm()
        #expect(equal == nil && draft.text == "9999")
    }

    @Test func invalidDraftRemainsCorrectable() {
        var draft = NumberDraft(value: 16, range: 4...64)
        draft.edit("")
        _ = draft.confirm(final: false)
        #expect(draft.issue == nil && draft.text == "")
        _ = draft.confirm()
        #expect(draft.issue == .required && draft.value == 16)
        for (text, issue) in [(".", NumberDraft.Issue.required), (".1", .range),
                              ("65", .range), ("3", .range), (String(repeating: "9", count: 64), .overflow)] {
            draft.edit(text)
            #expect(draft.issue == nil)
            _ = draft.confirm()
            draft.reload(16)
            #expect(draft.issue == issue && draft.text == text && draft.value == 16)
        }
        draft.cancel()
        #expect(draft.issue == nil && draft.text == "16")
        draft.edit("17")
        draft.reload(20)
        let stale = draft.confirm()
        #expect(stale == nil && draft.text == "20")
    }

    @Test func stepsUseTheUnclampedDraftAndReplacePendingEdits() {
        var draft = NumberDraft(value: 16, range: 4...64)
        for (text, delta, expected) in [("2", 10, 12), ("12.8", 1, 13), ("2", 1, 4), (".", 10, 14),
                                        ("", -1, 13), (String(Int.max), 10, 64), ("64", 1, 64), ("5", -10, 4)] {
            draft.edit(text)
            _ = draft.step(by: delta)
            let repeated = draft.confirm()
            #expect(draft.value == expected && draft.text == String(expected) && repeated == nil)
        }
    }
}

@MainActor
struct NumberCommitTimerTests {
    private final class Clock {
        var now = ContinuousClock.now
        var deadlines: [ContinuousClock.Instant] = []
        var waiting: [CheckedContinuation<Void, Never>] = []

        func release() {
            let held = waiting
            waiting.removeAll()
            for task in held { task.resume() }
        }
    }

    @Test func overdueFirstDispatchCommitsWithoutStartingAnotherWait() async {
        let clock = Clock()
        var commits = 0
        var writes: [Int] = []
        var draft = NumberDraft(value: 4, range: 1...9999)
        let timer = NumberCommitTimer(now: { clock.now }, wait: { clock.deadlines.append($0) })
        draft.edit("12")
        let task = timer.schedule {
            commits += 1
            if let value = draft.confirm(final: false) { writes.append(value) }
        }
        // Still in the editing actor turn. The task cannot have started yet.
        clock.now = clock.now.advanced(by: .milliseconds(436))
        await task.value
        #expect(clock.deadlines.isEmpty && commits == 1 && writes == [12])
        let blur = draft.confirm()
        #expect(blur == nil)
    }

    @Test func cancelledWakeCannotCommitOrDisarmTheNextEdit() async throws {
        let clock = Clock()
        var draft = NumberDraft(value: 4, range: 1...9999)
        var commits = 0
        var writes: [Int] = []
        let timer = NumberCommitTimer(now: { clock.now }, wait: { deadline in
            clock.deadlines.append(deadline)
            await withCheckedContinuation { clock.waiting.append($0) }
        })
        defer { timer.cancel(); clock.release() }
        func edit(_ value: String) -> Task<Void, Never> {
            draft.edit(value)
            return timer.schedule {
                commits += 1
                if let number = draft.confirm(final: false) { writes.append(number) }
            }
        }
        func waitForRegistration() async throws {
            for _ in 0..<100 where clock.waiting.isEmpty { await Task.yield() }
            try #require(clock.waiting.count == 1)
        }
        let start = clock.now
        let old = edit("1")
        try await waitForRegistration()
        clock.now = start.advanced(by: .milliseconds(400))
        clock.release()
        let current = edit("12")
        await old.value
        try await waitForRegistration()
        #expect(commits == 0 && writes.isEmpty && draft.text == "12")
        #expect(clock.deadlines == [start.advanced(by: .milliseconds(400)), start.advanced(by: .milliseconds(800))])
        clock.now = start.advanced(by: .milliseconds(800))
        clock.release()
        await current.value
        #expect(commits == 1 && writes == [12])

        let composing = edit("123")
        try await waitForRegistration()
        clock.now = start.advanced(by: .milliseconds(1200))
        clock.release()
        timer.cancel()
        await composing.value
        #expect(commits == 1 && writes == [12])
    }
}
