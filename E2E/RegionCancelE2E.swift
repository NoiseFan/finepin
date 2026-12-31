import AppKit

@MainActor
enum RegionCancelE2E {
    static func run(appURL: URL) throws {
        try RegionCaptureFixture.withCandidate(appURL: appURL, guardedSavePanel: true, afterExit: { directory in
            try expectEmpty([URL.desktopDirectory, directory], step: "after-candidate-exit")
        }) { fixture in
            // Observe only the isolated Desktop and this run's private directory.
            let outputs = [URL.desktopDirectory, fixture.directory]
            try expectEmpty(outputs, step: "baseline")

            _ = try fixture.enterRegion(round: 1)
            try fixture.escapeOverlay()
            try fixture.expectClosed()
            try expectEmpty(outputs, step: "escape-before-drag")

            _ = try fixture.select(round: 2)
            try fixture.verifyOutputDirectory()
            let panel = try fixture.openSavePanel()
            try fixture.cancelGuardedPanel(panel)
            try fixture.verifyOutputDirectory()
            try expectEmpty(outputs, step: "escape-save-panel")
            try fixture.escapeOverlay()
            try fixture.expectClosed()
            try expectEmpty(outputs, step: "escape-restored-selection")

            _ = try fixture.select(round: 3)
            try fixture.escapeOverlay()
            try fixture.expectClosed()
            try expectEmpty(outputs, step: "reenter-and-cancel")
        }
    }

    static func expectEmpty(_ directories: [URL], step: String) throws {
        for directory in directories {
            let contents = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            let count = contents.filter { $0 != ".DS_Store" }.count
            if step == "baseline", count != 0 {
                throw RunnerError.desktopBlocked("expected=empty-fixture-directories actual=nonempty")
            }
            guard count == 0 else {
                throw RunnerError.assertionFailed("\(step) expected=empty-output actual=\(count)-entries")
            }
        }
        print("STEP_PASS name=\(step) outputs=0")
    }
}
