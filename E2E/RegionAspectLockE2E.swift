import AppKit

@MainActor
enum RegionAspectLockE2E {
    static func run(appURL: URL) throws {
        var saved: [String: Data] = [:]
        try RegionCaptureFixture.withCandidate(appURL: appURL,
                                               guardedSavePanel: true, afterExit: { directory in
            try RegionSavePNGE2E.checkDirectory(directory, previous: saved, newName: nil)
        }) { fixture in
            // AX coordinates increase downwards. The lower left stays at (-416, +280)
            // relative to the grid intersection throughout all three edits.
            let initial = CGRect(x: fixture.selection.midX - 416, y: fixture.selection.midY + 136,
                                 width: 224, height: 144)
            let crop = CGRect(x: -416, y: -320, width: 800, height: 600)
            try fixture.requireExpansionRoom(from: initial, to: crop.size)
            print("STEP_START name=prepare-unlocked-selection initial=224x144")
            let palette = try fixture.select(round: 1, rect: initial)
            let pin = try fixture.rightEdgePin()
            try fixture.submitSize(.width, value: 400, locked: false, expected: CGSize(width: 400, height: 144))
            try fixture.rightEdgePin(matching: pin.offsetBy(dx: 176, dy: 0))
            try fixture.submitSize(.height, value: 300, locked: false, expected: CGSize(width: 400, height: 300))
            let before = try fixture.rightEdgePin(matching: pin.offsetBy(dx: 176, dy: -156))

            try fixture.clickAspectLock()
            try fixture.rightEdgePin(matching: before)
            try fixture.submitSize(.width, value: 800, locked: true, expected: crop.size)
            try fixture.rightEdgePin(matching: before.offsetBy(dx: 400, dy: -300))

            // Save As must not be the event that commits the edited width.
            let name = "AspectLock-\(UUID().uuidString).png"
            saved[name] = try RegionSavePNGE2E.saveAndVerify(
                fixture, name: name, palette: palette, previous: saved, expectedCrop: crop
            )
            print("STEP_PASS name=locked-width file=\(name)")
        }
    }
}
