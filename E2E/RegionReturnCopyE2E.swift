import AppKit

@MainActor
enum RegionReturnCopyE2E {
    static func run(appURL: URL) throws {
        var copy: ReturnCopy?
        defer { copy?.checkLateWrite() }
        try RegionCaptureFixture.withCandidate(appURL: appURL, selectionOffset: CGPoint(x: 27, y: 19)) { fixture in
            for round in 1...2 {
                let attempt = try ReturnCopy()
                copy = attempt
                _ = try attempt.selectAndCopy(fixture, round: round, rect: fixture.selection)
            }
        }
    }
}

@MainActor
final class ReturnCopy {
    private let board = NSPasteboard.general
    private let before: Int
    private var pending: (scale: CGFloat, palette: [RegionCopyFixture.RGB])?

    init() throws {
        before = board.changeCount
        guard board.pasteboardItems?.isEmpty == true, board.changeCount == before else {
            throw RunnerError.desktopBlocked("return-copy expected=empty-isolated-clipboard actual=unavailable")
        }
    }

    func selectAndCopy(_ fixture: RegionCaptureFixture, round: Int, rect: CGRect) throws
        -> ([RegionCopyFixture.RGB], RegionCaptureFixture.SelectionFrames) {
        print("STEP_START name=return-copy round=\(round)")
        let palette = try fixture.selectForReturnCopy(round: round, rect: rect)
        guard let confirmed = fixture.selectionFrames else {
            throw RunnerError.assertionFailed("return-copy expected=selection-controls actual=missing")
        }
        let scale = fixture.scale
        try fixture.pressReturnOnCanvas {
            guard board.pasteboardItems?.isEmpty == true, board.changeCount == before else {
                throw RunnerError.assertionFailed("before-return expected=unchanged-clipboard actual=changed")
            }
        }
        pending = (scale, palette)
        try fixture.expectClosed()
        pending = nil
        try verifyAndClear(scale: scale, palette: palette)
        print("STEP_PASS name=return-copy round=\(round)")
        return (palette, confirmed)
    }

    // On failure, wait for candidate teardown before checking for a late write.
    func checkLateWrite() {
        guard let pending, board.changeCount != before else { return }
        do { try verifyAndClear(scale: pending.scale, palette: pending.palette) }
        catch { fputs("CLEANUP_FAILED return-clipboard error=\(error)\n", stderr) }
    }

    private func verifyAndClear(scale: CGFloat, palette: [RegionCopyFixture.RGB]) throws {
        let copied = board.changeCount
        guard copied == before + 1, let items = board.pasteboardItems, items.count == 1,
              let item = items.first, item.types == [.png], let png = item.data(forType: .png),
              board.changeCount == copied else {
            throw RunnerError.assertionFailed("return-copy expected=one-new-PNG actual=invalid-or-replaced changes=\(copied - before)")
        }
        try RegionSavePNGE2E.verify(png, scale: scale, palette: palette)

        // A changed or unverified clipboard must be left untouched.
        guard board.changeCount == copied else {
            throw RunnerError.assertionFailed("CLEANUP_FAILED return-clipboard expected=owned actual=replaced")
        }
        let cleared = board.clearContents()
        guard board.pasteboardItems?.isEmpty == true, board.changeCount == cleared else {
            throw RunnerError.assertionFailed("CLEANUP_FAILED return-clipboard expected=empty actual=changed")
        }
        print("CLEANUP_PASS return-clipboard")
    }
}
