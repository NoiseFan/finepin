import AppKit

@MainActor
enum RegionSaveRetryE2E {
    static func run(appURL: URL) throws {
        let id = UUID().uuidString
        let cancelled = "Cancel-\(id).png"
        let retry = "Retry-\(id).png"
        var saved: [String: Data] = [:]
        try RegionCaptureFixture.withCandidate(appURL: appURL, selectionOffset: CGPoint(x: 27, y: 19), afterExit: { directory in
            try RegionSavePNGE2E.checkDirectory(directory, previous: saved, newName: nil)
            print("STEP_PASS name=after-exit only=\(retry)")
        }) { fixture in
            try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: [:], newName: nil)
            let palette = try fixture.select(round: 1)

            print("STEP_START name=cancel-named-save file=\(cancelled)")
            let panel = try fixture.openSavePanel()
            try fixture.cancelSavePanel(panel, name: cancelled)
            try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: [:], newName: nil)
            print("STEP_PASS name=cancel-named-save outputs=0")

            print("STEP_START name=retry-same-selection file=\(retry)")
            let png = try RegionSavePNGE2E.saveAndVerify(fixture, name: retry, palette: palette, previous: [:])
            saved[retry] = png
            print("STEP_PASS name=retry-same-selection only=\(retry) bytes=\(png.count)")
        }
    }
}
