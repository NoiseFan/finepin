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
