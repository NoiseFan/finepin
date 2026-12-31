import AppKit

@MainActor
enum RegionWidthEscapeE2E {
    static func run(appURL: URL) throws {
        var saved: [String: Data] = [:]
        try RegionCaptureFixture.withCandidate(appURL: appURL, selectionOffset: CGPoint(x: 27, y: 19),
                                               guardedSavePanel: true, afterExit: { directory in
            try RegionSavePNGE2E.checkDirectory(directory, previous: saved, newName: nil)
        }) { fixture in
            print("STEP_START name=discard-unlocked-width initial=400x300")
            let rect = CGRect(x: fixture.selection.midX - 200, y: fixture.selection.midY - 150, width: 400, height: 300)
            let palette = try fixture.select(round: 1, rect: rect)
            let pin = try fixture.rightEdgePin()
            let width = try fixture.clickUnlockedWidth()
            try fixture.typeWidth450(in: width)
            try fixture.discardWidthWithEscape(in: width)
            try fixture.rightEdgePin(matching: pin)

            // Only after observing the unchanged selection may Save As move focus.
            let name = "WidthEscape-\(UUID().uuidString).png"
            saved[name] = try RegionSavePNGE2E.saveAndVerify(
                fixture, name: name, palette: palette, previous: saved,
                expectedCrop: CGRect(x: -173, y: -131, width: 400, height: 300)
            )
            print("STEP_PASS name=discard-unlocked-width file=\(name)")
        }
    }
}
