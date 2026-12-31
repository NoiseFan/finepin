import AppKit
import ApplicationServices
import Carbon.HIToolbox

@MainActor
enum RegionSaveNameTypingE2E {
    static func run(appURL: URL) throws {
        try RegionCaptureFixture.withCandidate(appURL: appURL, afterExit: { directory in
            try RegionSavePNGE2E.checkDirectory(directory, previous: [:], newName: nil)
        }) { fixture in
            try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: [:], newName: nil)
            _ = try fixture.select(round: 1)
            let panel = try fixture.openSavePanel()
            let destination = RegionSaveDestination(fixture, panel)
            let (field, initial) = try destination.chooseDirectoryAndVerify()
            let name = "s\(Int.random(in: 10_000_000...99_999_999))" + (initial.hasSuffix(".png") ? ".png" : "")

            print("STEP_START name=type-save-name file=\(name)")
            try destination.typeName(name, in: field, replacing: initial)
            try destination.verifyDestination(field: field, filename: name)
            print("STEP_PASS name=type-save-name file=\(name) pid=\(fixture.process.processIdentifier)")

            try fixture.cancelSavePanel(panel, field: field, filename: name)
            try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: [:], newName: nil)
            try fixture.escapeOverlay()
            try fixture.expectClosed()
            try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: [:], newName: nil)
        }
    }
}

private extension RegionSaveDestination {
    func typeName(_ name: String, in field: AXUIElement, replacing initial: String) throws {
        // Use real unmodified ANSI keys, including S, which the canvas also handles.
        let keys = [
            "s": kVK_ANSI_S, "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
            "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7,
            "8": kVK_ANSI_8, "9": kVK_ANSI_9, ".": kVK_ANSI_Period, "p": kVK_ANSI_P,
            "n": kVK_ANSI_N, "g": kVK_ANSI_G
        ]
        try requireTypingLayout()
        try fixture.sendSavePanelKey(CGKeyCode(kVK_ANSI_A), flags: .maskCommand,
                                     panel: panel, field: field, filename: initial)
        var prefix = ""
        for character in name {
            guard let code = keys[String(character)] else {
                throw RunnerError.assertionFailed("save-name-key expected=known-key actual=\(character)")
            }
            try requireTypingLayout()
            try fixture.sendSavePanelKey(CGKeyCode(code), panel: panel, field: field,
                                         filename: prefix.isEmpty ? initial : prefix)
            prefix.append(character)
            try ax.wait("save-name-prefix", expected: prefix) { actual -> Void? in
                guard CFEqual(try fixture.requirePanelFocus(panel), field) else {
                    throw RunnerError.assertionFailed("save-name-focus expected=original-field actual=changed")
                }
                guard let text = try ax.attribute(field, kAXValueAttribute, optional: true) as? String else {
                    throw blocked("readable-save-name")
                }
                actual = text
                return text == prefix ? () : nil
            }
        }
    }

    func requireTypingLayout() throws {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
            throw blocked("keyboard-layout")
        }
        let id = withExtendedLifetime(source) {
            Unmanaged<CFString>.fromOpaque(property).takeUnretainedValue() as String
        }
        guard id == "com.apple.keylayout.US" || id == "com.apple.keylayout.ABC" else {
            throw blocked("US-or-ABC-keyboard-layout")
        }
    }
}
