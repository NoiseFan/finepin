import AppKit

@MainActor
enum RegionReturnCopyE2E {
    static func run(appURL: URL) throws {
        // If the overlay fails to close after Return, wait for candidate teardown
        // before checking for a late clipboard write. Keep the original failure.
        var pending: ReturnCopyOutput?
        defer {
            if let pending, pending.board.changeCount != pending.before {
                do { try pending.verifyAndClear() }
                catch { fputs("CLEANUP_FAILED return-clipboard error=\(error)\n", stderr) }
            }
        }

        try RegionCaptureFixture.withCandidate(appURL: appURL, selectionOffset: CGPoint(x: 27, y: 19)) { fixture in
            let board = NSPasteboard.general
            for round in 1...2 {
                print("STEP_START name=return-copy round=\(round)")
                let before = board.changeCount
                guard board.pasteboardItems?.isEmpty == true, board.changeCount == before else {
                    throw RunnerError.desktopBlocked("return-copy expected=empty-isolated-clipboard actual=unavailable")
                }
                let palette = try fixture.selectForReturnCopy(round: round)
                let output = ReturnCopyOutput(board: board, before: before, scale: fixture.scale, palette: palette)
                try fixture.pressReturnOnCanvas {
                    guard board.pasteboardItems?.isEmpty == true, board.changeCount == before else {
                        throw RunnerError.assertionFailed("before-return expected=unchanged-clipboard actual=changed")
                    }
                }
                pending = output
                try fixture.expectClosed()
                pending = nil
                try output.verifyAndClear()
                print("STEP_PASS name=return-copy round=\(round)")
            }
        }
    }
}

@MainActor
private struct ReturnCopyOutput {
    let board: NSPasteboard
    let before: Int
    let scale: CGFloat
    let palette: [RegionCopyFixture.RGB]

    func verifyAndClear() throws {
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
