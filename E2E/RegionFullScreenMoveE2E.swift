import AppKit

@MainActor
enum RegionFullScreenMoveE2E {
    static func run(appURL: URL) throws {
        let offset = CGPoint(x: 21, y: 17)
        var saved: [String: Data] = [:]
        try RegionCaptureFixture.withCandidate(appURL: appURL, selectionOffset: offset, afterExit: { directory in
            try RegionSavePNGE2E.checkDirectory(directory, previous: saved, newName: nil)
        }) { fixture in
            let palette = try fixture.enterRegion(round: 1)
            try fixture.pressFWhileWaiting()
            let screen = fixture.displaySize
            try fixture.expectScreenSelection(screen, step: "F-full-screen")

            // Grab the top-right handle 2 pt inside each edge. The bottom-left stays fixed.
            try fixture.dragAndCheckSelection(
                from: CGPoint(x: screen.width - 2, y: 2), to: CGPoint(x: 254, y: screen.height - 190),
                expected: CGRect(x: 0, y: screen.height - 192, width: 256, height: 192), step: "shrink-full-screen"
            )

            // The grid intersection is the display midpoint rounded down, positive y down.
            let grid = CGPoint(x: floor(screen.width / 2), y: floor(screen.height / 2))
            let crop = CGRect(x: -107, y: -79, width: 256, height: 192)
            try fixture.dragAndCheckSelection(
                from: CGPoint(x: 128, y: screen.height - 96), to: CGPoint(x: grid.x + offset.x, y: grid.y + offset.y),
                expected: crop.offsetBy(dx: grid.x, dy: grid.y), step: "move-reduced-selection"
            )
            let name = "FullScreenMove-\(UUID().uuidString).png"
            saved[name] = try RegionSavePNGE2E.saveAndVerify(
                fixture, name: name, palette: palette, previous: [:], expectedCrop: crop
            )
        }
    }
}
