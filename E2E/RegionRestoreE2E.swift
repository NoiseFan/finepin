import AppKit

@MainActor
enum RegionRestoreE2E {
    enum Action { case cancel, cancelSavePanel, returnCopy, saveAs }

    static func run(appURL: URL, action: Action = .cancel) throws {
        var saved: [String: Data] = [:]
        var copy: ReturnCopy?
        defer { copy?.checkLateWrite() }
        try RegionCaptureFixture.withCandidate(appURL: appURL, selectionOffset: CGPoint(x: 27, y: 19),
                                               guardedSavePanel: action == .saveAs, afterExit: { directory in
            if action == .saveAs, saved.count != 3 || saved["R12.png"] == nil {
                throw RunnerError.assertionFailed("restore-files expected=A,R12.png,B actual=\(saved.count)-files")
            }
            try RegionSavePNGE2E.checkDirectory(directory, previous: saved, newName: nil)
        }) { fixture in
            if action == .returnCopy { copy = try ReturnCopy() }
            let b = fixture.selection
            let a = CGRect(x: b.minX - 24, y: b.minY - 16, width: 192, height: 120)
            print("STEP_START name=save-A")
            let first = try fixture.select(round: 1, rect: a)
            let original = "A-\(UUID().uuidString).png"
            saved[original] = try RegionSavePNGE2E.saveAndVerify(
                fixture, name: original, palette: first, previous: saved,
                expectedCrop: CGRect(x: -109, y: -69, width: 192, height: 120)
            )

            let second: [RegionCopyFixture.RGB]
            let confirmed: RegionCaptureFixture.SelectionFrames
            if let copy {
                (second, confirmed) = try copy.selectAndCopy(fixture, round: 2, rect: b)
            } else {
                // Finepin #63 records B on confirmation, before Save As or cancellation.
                let step = action == .saveAs ? "confirm-and-save-B" : "confirm-and-cancel-B"
                print("STEP_START name=\(step)")
                second = try fixture.select(round: 2, rect: b)
                guard let frames = fixture.selectionFrames else {
                    throw RunnerError.assertionFailed("confirm-B expected=selection-controls actual=missing")
                }
                confirmed = frames
                if action == .cancelSavePanel {
                    print("STEP_START name=cancel-save-panel-B")
                    let panel = try fixture.openSavePanel()
                    try fixture.cancelSavePanel(panel, name: "Cancelled-\(UUID().uuidString).png")
                    try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: saved, newName: nil)
                    print("STEP_PASS name=cancel-save-panel-B selection=B only=\(original)")
                }
                if action == .saveAs {
                    guard second.map(\.color) != first.map(\.color) else {
                        throw RunnerError.assertionFailed("confirm-B expected=new-palette actual=reused")
                    }
                    let name = "R12.png"
                    saved[name] = try RegionSavePNGE2E.saveAndVerify(
                        fixture, name: name, palette: second, previous: saved
                    )
                    print("STEP_PASS name=\(step) file=\(name)")
                } else {
                    try fixture.escapeOverlay()
                    try fixture.expectClosed()
                }
            }
            try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: saved, newName: nil)

            print("STEP_START name=restore-B-on-new-grid")
            let current = try fixture.enterRegion(round: 3)
            guard current.map(\.color) != first.map(\.color), current.map(\.color) != second.map(\.color) else {
                throw RunnerError.assertionFailed("restore-grid expected=new-palette actual=reused")
            }
            try fixture.restoreSelection(matching: confirmed)
            let restored = "B-\(UUID().uuidString).png"
            saved[restored] = try RegionSavePNGE2E.saveAndVerify(
                fixture, name: restored, palette: current, previous: saved
            )
            print("STEP_PASS name=restore-B-on-new-grid file=\(restored)")
        }
    }
}
