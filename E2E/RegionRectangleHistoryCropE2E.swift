import AppKit
import ApplicationServices

@MainActor
enum RegionRectangleHistoryCropE2E {
    static func run(appURL: URL) throws {
        guard #available(macOS 15.2, *),
              ProcessInfo.processInfo.environment["FINEPIN_AUTHORIZED_FIXTURE_DESKTOP"] == "1",
              CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess(),
              NSScreen.screens.count == 1, let screen = NSScreen.screens.first,
              screen.frame.origin == .zero, screen.backingScaleFactor == 1 else {
            throw RunnerError.desktopBlocked("rectangle-history requires=authorized-single-1x,macos-15.2,recording,post-events")
        }
        try StatusItemMenuE2E.requireDesktop()
        do {
            try WindowInputAudit.perform(throughEditor: false, editor: {}, recovery: {
                try WindowRecoveryE2E.withCleanup("rectangle-history-AX", {
                    try exercise(appURL, screen: screen)
                }, cleanup: { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0) == .success })
            }, observe: WindowRecoveryInput.observe, log: { print($0) })
        } catch let failure as WindowInputAudit.Blocked {
            throw RunnerError.desktopBlocked("rectangle-history pointer-or-input phase=\(failure.phase.rawValue)")
        }
    }

    @available(macOS 15.2, *)
    private static func exercise(_ appURL: URL, screen: NSScreen) throws {
        let name = "RectangleHistory-\(UUID().uuidString).png"
        var saved: Data?
        try RegionCaptureFixture.withCandidate(appURL: appURL, selectionOffset: CGPoint(x: -8, y: 8),
                                               guardedSavePanel: true, strictCleanup: true, afterExit: { directory in
            guard let saved else { throw RunnerError.assertionFailed("rectangle-history missing-output") }
            try RegionSavePNGE2E.checkDirectory(directory, previous: [name: saved], newName: nil)
            print("STEP_PASS name=rectangle-after-exit unchanged=1")
        }) { fixture in
            try fixture.verifyOutputDirectory()
            try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: [:], newName: nil)
            // This selection helper adds a per-run color marker. It never invokes Copy.
            let palette = try fixture.selectForReturnCopy(round: 1, rect: fixture.selection)
            let quick = try RectangleSurface(fixture, screen: screen, palette: palette)
            let start = fixture.selection.origin
            try quick.press("tool.rectangle")
            try quick.checkStyle()
            try quick.check("blank", nil, undo: false, redo: false)
            try quick.drag(from: CGPoint(x: 16, y: 42), through: [CGPoint(x: 128, y: 94)])
            // Contrasting transient feedback makes even a dashed line on the red stroke observable.
            try quick.press("rectangle.black")
            try quick.check("created", CGRect(x: 16, y: 42, width: 112, height: 52), undo: true, redo: false)
            // First quarter of the stroke, clear of the corner and midpoint handles.
            try quick.drag(from: CGPoint(x: 44, y: 42), through: [CGPoint(x: 58, y: 54)])
            let moved = CGRect(x: 30, y: 54, width: 112, height: 52)
            try quick.check("moved", moved, undo: true, redo: false)
            try quick.drag(from: CGPoint(x: 142, y: 106), through: [
                CGPoint(x: 188, y: 122), CGPoint(x: 98, y: 90), CGPoint(x: 164, y: 116)
            ]) { index in
                let previews = [CGRect(x: 30, y: 54, width: 158, height: 68),
                                CGRect(x: 30, y: 54, width: 68, height: 36),
                                CGRect(x: 30, y: 54, width: 134, height: 62)]
                try quick.check("held-\(index)", previews[index], undo: true, redo: false, drawing: true)
            }
            try quick.check("resized", CGRect(x: 30, y: 54, width: 134, height: 62), undo: true, redo: false)
            try quick.press("undo")
            try quick.check("undo-resize", moved, undo: true, redo: true)

            // Shift both crop axes. The left stroke is ten pixels outside the new image.
            try fixture.adjustSelection(from: start, to: CGPoint(x: start.x + 40, y: start.y + 24),
                                        expectedCrop: CGRect(x: -80, y: -40, width: 184, height: 120))
            let createdCrop = CGRect(x: -24, y: 18, width: 112, height: 52)
            let movedCrop = CGRect(x: -10, y: 30, width: 112, height: 52)
            let resizedCrop = CGRect(x: -10, y: 30, width: 134, height: 62)
            try quick.check("cropped", movedCrop, undo: true, redo: true)
            let controls = try fixture.openToolbarEditor(expectedTitle: "Finepin Editor · 184 × 120 px")
            let editor = try RectangleSurface(fixture, screen: screen, palette: palette, editor: controls.window)
            try editor.check("handoff", movedCrop, undo: true, redo: true)
            try editor.resize()
            try editor.check("window-resized", movedCrop, undo: true, redo: true)
            try editor.press("redo")
            try editor.check("redo-resize", resizedCrop, undo: true, redo: false)
            try editor.press("undo")
            try editor.check("undo-3", movedCrop, undo: true, redo: true)
            try editor.press("undo")
            try editor.check("undo-2", createdCrop, undo: true, redo: true)
            try editor.press("undo")
            try editor.check("undo-1", nil, undo: false, redo: true)
            try editor.press("redo")
            try editor.check("redo-1", createdCrop, undo: true, redo: true)
            try editor.press("redo")
            try editor.check("redo-2", movedCrop, undo: true, redo: true)
            try editor.press("redo")
            try editor.check("redo-3", resizedCrop, undo: true, redo: false)

            // Deselect in blank space, then select by the visible stroke and move it fully into the image.
            try editor.drag(from: CGPoint(x: 164, y: 104), through: [])
            try editor.check("deselected", resizedCrop, undo: true, redo: false, selected: false)
            try editor.drag(from: CGPoint(x: 24, y: 30), through: [CGPoint(x: 52, y: 22)])
            try editor.check("move-again", CGRect(x: 18, y: 22, width: 134, height: 62), undo: true, redo: false)
            let panel = try fixture.openEditorSavePanel(in: controls.window, saveAs: controls.saveAs)
            saved = try RegionSavePNGE2E.savePNG(fixture, panel: panel, name: name, previous: [:]) { png in
                try RectanglePixels.verifyPNG(png, palette: palette)
                print("STEP_PASS name=rectangle-png pixels=22080 checked=grid,marker,stroke,handles,guide,alpha")
            }
        }
    }
}
