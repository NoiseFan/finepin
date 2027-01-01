import AppKit
import Foundation

private struct PlanFile: Decodable {
    let schemaVersion: Int
    let suite: String
    let cases: [E2ECase]
}

private struct E2ECase: Decodable {
    let id: String
    let title: String
    let status: String
    let requires: [String]
    let steps: [String]
    let assertions: [String]
}

private enum ReadyCase: String {
    case launchIdentity = "app.launch.identity"
    case settingsButtons = "capture.settings.buttons"
    case settingsRegion = "capture.settings.region"
    case settingsFullScreen = "capture.settings.full-screen"
    case settingsFullScreenEditor = "capture.settings.full-screen-editor"
    case statusItemMenu = "app.status-item.menu"
    case quitMenuItem = "app.quit.menu-item"
    case regionAdjustSelection = "capture.region.adjust-selection"
    case regionFullScreenMove = "capture.region.full-screen-move"
    case regionSaveRetry = "capture.region.save-as-retry"
    case regionSaveNameTyping = "capture.region.save-name-typing"
    case regionCancel = "capture.region.cancel"
    case regionWidthReturn = "capture.region.width-return"
    case regionWidthEscape = "capture.region.width-escape"
    case regionAspectLock = "capture.region.aspect-lock"
    case windowOverlapHoverSave = "capture.window.overlap-hover-save"
    case windowShadowWhiteBackground = "capture.window.shadow-white-background"
    case windowFailureRecovery = "capture.window.failure-recovery"
    case windowCompleteImage = "capture.window.complete-image"
    case windowOutputParity = "capture.window.output-parity"
    case windowSingleSavePNG = "capture.window.single-save-png"
    case regionToolbarEditorSavePNG = "capture.region.toolbar-editor-save-png"
    case regionSavePNG = "capture.region.save-png"
    case regionRestore = "capture.region.restore-after-cancel"
    case regionRestoreAfterPanelCancel = "capture.region.restore-after-panel-cancel"
    case regionRestoreAfterCopy = "capture.region.restore-after-copy"
    case regionRestoreAfterSaveAs = "capture.region.restore-after-save-as"
    case regionToolbarCopy = "capture.region.toolbar-copy"
    case regionReturnCopy = "capture.region.return-copy"
}

enum RunnerError: Error, CustomStringConvertible {
    case usage(String)
    case invalidManifest(String)
    case missingCase(String)
    case blockedCases([String])
    case missingApp(URL)
    case invalidApp(String)
    case launchFailed(String)
    case assertionFailed(String)
    case desktopBlocked(String)

    var description: String {
        switch self {
        case .usage(let message), .invalidManifest(let message), .missingCase(let message),
                .invalidApp(let message), .launchFailed(let message), .assertionFailed(let message):
            return message
        case .blockedCases(let ids):
            return "CASE_BLOCKED summary=\(ids.joined(separator: ","))"
        case .missingApp(let url):
            return "CASE_BLOCKED reason=missing-built-app path=\(url.path)"
        case .desktopBlocked(let reason):
            return "CASE_BLOCKED reason=\(reason)"
        }
    }
}

@main
@MainActor
struct FinepinE2E {
    static func main() {
        do {
            let command = try Command.parse(Array(CommandLine.arguments.dropFirst()))
            if case .probeDesktop = command {
                print(URL.desktopDirectory.path)
                return
            }
            let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FINEPIN_E2E_ROOT"] ?? FileManager.default.currentDirectoryPath)
            let plan = try loadPlan(at: root.appendingPathComponent("E2E/plans.json"))

            switch command {
            case .help:
                printHelp()
            case .list:
                printList(plan)
            case .run(let ids):
                let blocked = try run(ids: ids, from: plan, root: root)
                if !blocked.isEmpty {
                    throw RunnerError.blockedCases(blocked)
                }
            case .probeDesktop:
                print(URL.desktopDirectory.path)
            }
        } catch let error as RunnerError {
            fputs("\(error)\n", stderr)
            exit(exitCode(for: error))
        } catch {
            fputs("E2E runner error: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func loadPlan(at url: URL) throws -> PlanFile {
        guard let data = try? Data(contentsOf: url) else {
            throw RunnerError.invalidManifest("Missing E2E plan manifest at \(url.path)")
        }
        do {
            let plan = try JSONDecoder().decode(PlanFile.self, from: data)
            guard plan.schemaVersion == 1, plan.suite == "finepin", !plan.cases.isEmpty else {
                throw RunnerError.invalidManifest("Unsupported or empty E2E plan manifest at \(url.path)")
            }
            let validStatuses = Set(["ready", "planned", "blocked"])
            guard plan.cases.allSatisfy({ validStatuses.contains($0.status) }) else {
                throw RunnerError.invalidManifest("E2E plan contains an unsupported case status at \(url.path)")
            }
            if let orphan = plan.cases.first(where: { $0.status == "ready" && ReadyCase(rawValue: $0.id) == nil }) {
                throw RunnerError.invalidManifest("Ready E2E case has no runner: \(orphan.id)")
            }
            return plan
        } catch let error as RunnerError {
            throw error
        } catch {
            throw RunnerError.invalidManifest("Invalid E2E plan manifest at \(url.path): \(error)")
        }
    }

    private static func printHelp() {
        print("Usage: finepin-e2e [--list | --case <id> | --all | --help]")
        print("The runner never builds Finepin. Set FINEPIN_APP to a prebuilt Finepin.app for ready cases.")
    }

    private static func printList(_ plan: PlanFile) {
        print("suite=\(plan.suite) schema=\(plan.schemaVersion)")
        for testCase in plan.cases {
            let requirements = testCase.requires.joined(separator: ",")
            print("\(testCase.id)\t\(testCase.status)\t\(testCase.title)\trequires=\(requirements)")
        }
    }

    private static func run(ids: [String], from plan: PlanFile, root: URL) throws -> [String] {
        var selected: [E2ECase] = []
        for id in (ids.isEmpty ? plan.cases.map(\.id) : ids) {
            guard let testCase = plan.cases.first(where: { $0.id == id }) else {
                throw RunnerError.missingCase("Unknown E2E case '\(id)'. Use --list to see available cases.")
            }
            selected.append(testCase)
        }

        var blockedIDs: [String] = []
        for testCase in selected {
            print("CASE_START id=\(testCase.id) title=\(testCase.title)")
            print("CASE_STATUS status=\(testCase.status)")
            if testCase.status != "ready" {
                let requirements = testCase.requires.joined(separator: ",")
                print("CASE_BLOCKED id=\(testCase.id) status=\(testCase.status) requires=\(requirements) reason=not-ready")
                blockedIDs.append(testCase.id)
                continue
            }
            switch ReadyCase(rawValue: testCase.id) {
            case .launchIdentity:
                try runLaunchIdentity(testCase, root: root)
            case .settingsButtons:
                try CaptureSettingsE2E.run(appURL: validatedApp())
            case .settingsRegion:
                try CaptureSettingsE2E.runRegion(appURL: validatedApp())
            case .settingsFullScreen:
                try CaptureSettingsE2E.runFullScreen(appURL: validatedApp())
            case .settingsFullScreenEditor:
                try CaptureSettingsE2E.runFullScreenEditor(appURL: validatedApp())
            case .statusItemMenu:
                try StatusItemMenuE2E.run(.inspect, appURL: validatedApp())
            case .quitMenuItem:
                try StatusItemMenuE2E.run(.quit, appURL: validatedApp())
            case .regionAdjustSelection:
                try RegionAdjustSelectionE2E.run(appURL: validatedApp())
            case .regionFullScreenMove:
                try RegionFullScreenMoveE2E.run(appURL: validatedApp())
            case .regionSaveRetry:
                try RegionSaveRetryE2E.run(appURL: validatedApp())
            case .regionSaveNameTyping:
                try RegionSaveNameTypingE2E.run(appURL: validatedApp())
            case .regionCancel:
                try RegionCancelE2E.run(appURL: validatedApp())
            case .regionWidthReturn:
                try RegionWidthReturnE2E.run(appURL: validatedApp())
            case .regionWidthEscape:
                try RegionWidthEscapeE2E.run(appURL: validatedApp())
            case .regionAspectLock:
                try RegionAspectLockE2E.run(appURL: validatedApp())
            case .windowOverlapHoverSave:
                try WindowPreselectE2E.run(appURL: validatedApp())
            case .windowShadowWhiteBackground:
                let appURL = try validatedApp()
                guard #available(macOS 14.4, *) else {
                    throw RunnerError.desktopBlocked("window-shadow requires=macOS-14.4")
                }
                guard ProcessInfo.processInfo.environment["FINEPIN_AUTHORIZED_FIXTURE_DESKTOP"] == "1" else {
                    throw RunnerError.desktopBlocked("window-shadow expected=authorized-isolated-synthetic-desktop actual=not-authorized")
                }
                guard CGPreflightScreenCaptureAccess() else {
                    throw RunnerError.desktopBlocked("window-shadow requires=runner-screen-recording")
                }
                guard NSScreen.screens.count == 1, let screen = NSScreen.screens.first,
                      screen.frame == CGRect(x: 0, y: 0, width: 3840, height: 2160), screen.backingScaleFactor == 1 else {
                    throw RunnerError.desktopBlocked("window-shadow requires=single-3840x2160-1x")
                }
                try WindowSavePNGE2E.run(appURL: appURL, compareNativeShadow: true)
            case .windowFailureRecovery:
                try WindowRecoveryE2E.run(appURL: validatedApp(), throughEditor: false)
            case .windowCompleteImage:
                try WindowRecoveryE2E.run(appURL: validatedApp(), throughEditor: true)
            case .windowOutputParity:
                try WindowOutputParityE2E.run(appURL: validatedApp())
            case .windowSingleSavePNG:
                try WindowSavePNGE2E.run(appURL: validatedApp())
            case .regionToolbarEditorSavePNG:
                try RegionEditorE2E.run(appURL: validatedApp())
            case .regionSavePNG:
                try RegionSavePNGE2E.run(appURL: validatedApp())
            case .regionRestore:
                try RegionRestoreE2E.run(appURL: validatedApp())
            case .regionRestoreAfterPanelCancel:
                try RegionRestoreE2E.run(appURL: validatedApp(), action: .cancelSavePanel)
            case .regionRestoreAfterCopy:
                try RegionRestoreE2E.run(appURL: validatedApp(), action: .returnCopy)
            case .regionRestoreAfterSaveAs:
                try RegionRestoreE2E.run(appURL: validatedApp(), action: .saveAs)
            case .regionToolbarCopy:
                try RegionToolbarCopyE2E.run(appURL: validatedApp())
            case .regionReturnCopy:
                try RegionReturnCopyE2E.run(appURL: validatedApp())
            case nil:
                throw RunnerError.invalidManifest("Ready E2E case has no runner: \(testCase.id)")
            }
            print("CASE_PASS id=\(testCase.id)")
        }
        return blockedIDs
    }

    private static func validatedApp() throws -> URL {
        guard let configuredApp = ProcessInfo.processInfo.environment["FINEPIN_APP"], !configuredApp.isEmpty else {
            throw RunnerError.missingApp(URL(fileURLWithPath: "<FINEPIN_APP is unset>"))
        }
        let appURL = URL(fileURLWithPath: configuredApp).standardizedFileURL.resolvingSymlinksInPath()
        let executable = appURL.appendingPathComponent("Contents/MacOS/Finepin")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw RunnerError.missingApp(appURL)
        }

        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let info = Bundle(url: appURL)?.infoDictionary else {
            throw RunnerError.invalidApp("Unable to read app Info.plist at \(infoURL.path)")
        }
        guard info["CFBundleIdentifier"] as? String == "dev.finepin.app" else {
            throw RunnerError.invalidApp("Unexpected CFBundleIdentifier in \(infoURL.path)")
        }
        guard info["CFBundleExecutable"] as? String == "Finepin" else {
            throw RunnerError.invalidApp("Unexpected CFBundleExecutable in \(infoURL.path)")
        }
        return appURL
    }

    private static func runLaunchIdentity(_ testCase: E2ECase, root: URL) throws {
        let executable = try validatedApp().appendingPathComponent("Contents/MacOS/Finepin")
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = root
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            throw RunnerError.launchFailed("Unable to launch \(executable.path): \(error)")
        }
        defer {
            if process.isRunning {
                process.terminate()
            }
            process.waitUntilExit()
        }

        let deadline = Date().addingTimeInterval(5)
        while process.isRunning == false && Date() < deadline {
            usleep(20_000)
        }
        guard process.isRunning else {
            throw RunnerError.assertionFailed("Finepin exited before the launch assertion completed")
        }
        print("STEP_PASS id=\(testCase.id) name=process-started pid=\(process.processIdentifier)")
        print("STEP_PASS id=\(testCase.id) name=bundle-identity bundle=dev.finepin.app executable=Finepin")
    }

    private static func exitCode(for error: RunnerError) -> Int32 {
        switch error {
        case .blockedCases, .missingApp, .desktopBlocked:
            return 3
        case .missingCase, .usage:
            return 2
        default:
            return 1
        }
    }
}

private enum Command {
    case help
    case list
    case run([String])
    case probeDesktop

    static func parse(_ arguments: [String]) throws -> Command {
        guard let first = arguments.first else { return .list }
        switch first {
        case "--help", "-h":
            guard arguments.count == 1 else { throw RunnerError.usage("--help cannot be combined with another option") }
            return .help
        case "--list":
            guard arguments.count == 1 else { throw RunnerError.usage("--list cannot be combined with another option") }
            return .list
        case "--all":
            guard arguments.count == 1 else { throw RunnerError.usage("--all cannot be combined with another option") }
            return .run([])
        case "--case":
            guard arguments.count == 2, !arguments[1].isEmpty else {
                throw RunnerError.usage("Usage: finepin-e2e --case <id>")
            }
            return .run([arguments[1]])
        case "--probe-desktop":
            guard arguments.count == 1 else { throw RunnerError.usage("--probe-desktop cannot be combined with another option") }
            return .probeDesktop
        default:
            throw RunnerError.usage("Unknown option '\(first)'. Use --help for usage.")
        }
    }
}
