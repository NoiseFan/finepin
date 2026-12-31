import AppKit

@MainActor
enum RegionAdjustSelectionE2E {
    private struct Gesture {
        let name: String
        let round: Int
        // Drag points are local to the initial 224 x 144 pt selection.
        let start: CGPoint
        let end: CGPoint
        // Independent crop relative to the grid intersection, positive y down.
        let crop: CGRect
    }

    private static let gestures = [
        Gesture(name: "move", round: 1, start: CGPoint(x: 112, y: 72), end: CGPoint(x: 88, y: 88),
                crop: CGRect(x: -109, y: -37, width: 224, height: 144)),
        Gesture(name: "edge", round: 2, start: CGPoint(x: 0, y: 72), end: CGPoint(x: 20, y: 72),
                crop: CGRect(x: -65, y: -53, width: 204, height: 144)),
        Gesture(name: "corner", round: 3, start: .zero, end: CGPoint(x: -16, y: -24),
                crop: CGRect(x: -101, y: -77, width: 240, height: 168))
    ]

    static func run(appURL: URL) throws {
        for gesture in gestures {
            try run(gesture, appURL: appURL)
        }
    }

    private static func run(_ gesture: Gesture, appURL: URL) throws {
        print("STEP_START name=adjust-\(gesture.name) expectedCrop=\(gesture.crop)")
        do {
            try export(gesture, appURL: appURL)
        } catch RunnerError.desktopBlocked(let reason) {
            throw RunnerError.desktopBlocked("\(reason) name=adjust-\(gesture.name)")
        } catch {
            throw RunnerError.assertionFailed("STEP_FAIL name=adjust-\(gesture.name) \(error)")
        }
        print("STEP_PASS name=adjust-\(gesture.name)")
    }

    private static func export(_ gesture: Gesture, appURL: URL) throws {
        var saved: [String: Data] = [:]
        try RegionCaptureFixture.withCandidate(appURL: appURL, selectionOffset: CGPoint(x: 27, y: 19), afterExit: { directory in
            try RegionSavePNGE2E.checkDirectory(directory, previous: saved, newName: nil)
        }) { fixture in
            let palette = try fixture.select(round: gesture.round)
            let rect = fixture.selection
            func point(_ local: CGPoint) -> CGPoint {
                CGPoint(x: rect.minX + local.x, y: rect.minY + local.y)
            }
            try fixture.adjustSelection(from: point(gesture.start), to: point(gesture.end), expectedCrop: gesture.crop)
            let name = "Adjusted-\(gesture.name)-\(UUID().uuidString).png"
            saved[name] = try RegionSavePNGE2E.saveAndVerify(
                fixture, name: name, palette: palette, previous: [:], expectedCrop: gesture.crop
            )
        }
    }
}
