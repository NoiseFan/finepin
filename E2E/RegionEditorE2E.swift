import AppKit

@MainActor
enum RegionEditorE2E {
    static func run(appURL: URL) throws {
        let name = "Editor-\(UUID().uuidString).png"
        var saved: Data?
        try RegionCaptureFixture.withCandidate(appURL: appURL, selectionOffset: CGPoint(x: 27, y: 19),
                                               guardedSavePanel: true, strictCleanup: true, afterExit: { directory in
            guard let saved else { throw RunnerError.assertionFailed("region-editor missing-output") }
            try RegionSavePNGE2E.checkDirectory(directory, previous: [name: saved], newName: nil)
            print("STEP_PASS name=region-editor-after-exit unchanged=1")
        }) { fixture in
            try fixture.verifyOutputDirectory()
            try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: [:], newName: nil)
            let scale = fixture.scale
            guard scale == 1 || scale == 2 else {
                throw RunnerError.desktopBlocked("region-editor expected=1x-or-2x actual=\(scale)")
            }
            let palette = try fixture.select(round: 1)
            let title = "Finepin Editor · \(Int(224 * scale)) × \(Int(144 * scale)) px"
            let editor = try fixture.openToolbarEditor(expectedTitle: title)
            let panel = try fixture.openEditorSavePanel(in: editor.window, saveAs: editor.saveAs)
            saved = try RegionSavePNGE2E.savePNG(fixture, panel: panel, name: name, previous: [:]) { png in
                try RegionSavePNGE2E.verify(png, scale: scale, palette: palette)
            }
            print("STEP_PASS name=region-editor-save file=\(name)")
        }
    }
}
