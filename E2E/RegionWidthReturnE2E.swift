import AppKit

@MainActor
enum RegionWidthReturnE2E {
    static func run(appURL: URL) throws {
        var saved: [String: Data] = [:]
        try RegionCaptureFixture.withCandidate(appURL: appURL, selectionOffset: CGPoint(x: 27, y: 19),
                                               guardedSavePanel: true, afterExit: { directory in
            try RegionSavePNGE2E.checkDirectory(directory, previous: saved, newName: nil)
        }) { fixture in
            print("STEP_START name=edit-unlocked-width initial=224x144")
            let palette = try fixture.select(round: 1)
            let pin = try fixture.rightEdgePin()
            let width = try fixture.clickUnlockedWidth()
            try fixture.typeWidth200(in: width)
            try fixture.commitWidthWithReturn(in: width, expected: CGSize(width: 200, height: 144))

            // Observe the new right edge before Save As can trigger a focus change.
            try fixture.rightEdgePin(matching: pin.offsetBy(dx: -24, dy: 0))

            // Shrinking the width keeps the left edge and both vertical bounds.
            let name = "Width-\(UUID().uuidString).png"
            saved[name] = try RegionSavePNGE2E.saveAndVerify(
                fixture, name: name, palette: palette, previous: saved,
                expectedCrop: CGRect(x: -85, y: -53, width: 200, height: 144)
            )
            print("STEP_PASS name=edit-unlocked-width file=\(name)")
        }
    }
}
