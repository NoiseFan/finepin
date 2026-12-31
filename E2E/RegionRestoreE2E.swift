import AppKit

@MainActor
enum RegionRestoreE2E {
    static func run(appURL: URL, cancelSavePanel: Bool = false) throws {
        var saved: [String: Data] = [:]
        try RegionCaptureFixture.withCandidate(appURL: appURL, selectionOffset: CGPoint(x: 27, y: 19), afterExit: { directory in
            try RegionSavePNGE2E.checkDirectory(directory, previous: saved, newName: nil)
        }) { fixture in
            // Finepin #63 records a confirmed rectangle even when the capture is cancelled.
            let b = fixture.selection
            let a = CGRect(x: b.minX - 24, y: b.minY - 16, width: 192, height: 120)
            print("STEP_START name=save-A")
            let first = try fixture.select(round: 1, rect: a)
            let original = "A-\(UUID().uuidString).png"
            saved[original] = try RegionSavePNGE2E.saveAndVerify(
                fixture, name: original, palette: first, previous: saved,
                expectedCrop: CGRect(x: -109, y: -69, width: 192, height: 120)
            )

            print("STEP_START name=confirm-and-cancel-B")
            let second = try fixture.select(round: 2, rect: b)
            guard let confirmed = fixture.selectionFrames else {
                throw RunnerError.assertionFailed("confirm-B expected=selection-controls actual=missing")
            }
            if cancelSavePanel {
                print("STEP_START name=cancel-save-panel-B")
                let panel = try fixture.openSavePanel()
                try fixture.cancelSavePanel(panel, name: "Cancelled-\(UUID().uuidString).png")
                try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: saved, newName: nil)
                print("STEP_PASS name=cancel-save-panel-B selection=B only=\(original)")
            }
            try fixture.escapeOverlay()
            try fixture.expectClosed()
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
