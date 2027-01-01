import AppKit
import ApplicationServices

@MainActor
enum WindowOutputParityE2E {
    private struct Controls {
        let window: AXUIElement
        let canvas: AXUIElement
        let image: CGRect
        let button: AXUIElement
        let buttonFrame: CGRect
    }

    private enum OutputKind: String { case copy, save, editor }

    private struct Artifact {
        let kind: OutputKind
        let previewSize: CGSize
        let surface: WindowOutputPixelSurface
    }

    static func run(appURL: URL) throws {
        try preflight()
        let isolation = try OutputIsolation()
        var isolationCleaned = false
        defer {
            if !isolationCleaned {
                do { try isolation.cleanup() }
                catch { fputs("CLEANUP_FAILED window-parity isolation=\(error)\n", stderr) }
            }
        }
        try isolation.verifyFoundationDesktopResolution()
        var artifacts: [Artifact] = []
        var desktop: DesktopOutputLedger?
        var clipboard: ClipboardFixture?
        var completed = false
        defer {
            desktop?.cleanupOwned()
            if !completed, let desktop {
                do { try desktop.assertRestored() }
                catch { fputs("CLEANUP_FAILED window-parity desktop=\(error)\n", stderr) }
            }
        }
        try RegionCaptureFixture.withCandidate(appURL: appURL, guardedSavePanel: true, strictCleanup: true,
                                               processEnvironment: isolation.environment,
                                               afterExit: { directory in
            try RegionSavePNGE2E.checkDirectory(directory, previous: [:], newName: nil)
            guard let desktop else {
                throw RunnerError.assertionFailed("window-parity expected=desktop-ledger actual=missing")
            }
            try desktop.assertRestored()
            try clipboard?.assertEmptyUnchanged()
            guard artifacts.count == 3, let first = artifacts.first else {
                throw RunnerError.assertionFailed("window-parity expected=three-outputs actual=\(artifacts.count)")
            }
            try WindowOutputParityCore.compare(artifacts.map(\.surface))
            let preview = first.previewSize
            guard artifacts.dropFirst().allSatisfy({ $0.previewSize == preview }) else {
                throw RunnerError.assertionFailed("window-parity preview-size expected=one actual=\(artifacts.map(\.previewSize))")
            }
            print("STEP_PASS name=window-output-parity outputs=copy,save,editor dimensions=\(first.surface.width)x\(first.surface.height) pixels=\(first.surface.width * first.surface.height)")
        }) { fixture in
            desktop = try DesktopOutputLedger(isolation: isolation)
            guard let desktop else { throw RunnerError.assertionFailed("window-parity expected=desktop-ledger actual=missing") }
            try WindowScene.withWindows(fixture, buttonlessTarget: true) { scene in
                let reference = try NativeShadowCapture.reference(for: scene, fixture: fixture)
                guard let screen = NSScreen.screens.first else {
                    throw RunnerError.desktopBlocked("window-parity expected=primary-display actual=missing")
                }
                let receiver = RegionCopyFixture(screen: screen)
            clipboard = try ClipboardFixture(requiringEmpty: true)
            guard let clipboard else { throw RunnerError.assertionFailed("window-parity expected=clipboard-fixture actual=missing") }
            try clipboard.assertEmptyUnchanged()
                try runCopy(round: 1, fixture: fixture, scene: scene, reference: reference,
                            receiver: receiver, desktop: desktop, clipboard: clipboard, artifacts: &artifacts)
                try runSave(round: 2, fixture: fixture, scene: scene, reference: reference,
                            desktop: desktop, clipboard: clipboard, artifacts: &artifacts)
                try runEditor(round: 3, fixture: fixture, scene: scene, reference: reference,
                              desktop: desktop, clipboard: clipboard, artifacts: &artifacts)
            }
        }
        try isolation.cleanup()
        isolationCleaned = true
        completed = true
    }

    private static func preflight() throws {
        guard #available(macOS 14.4, *),
              ProcessInfo.processInfo.environment["FINEPIN_AUTHORIZED_FIXTURE_DESKTOP"] == "1",
              CGPreflightScreenCaptureAccess(), CGPreflightPostEventAccess(),
              NSScreen.screens.count == 1, let screen = NSScreen.screens.first,
              screen.frame == CGRect(x: 0, y: 0, width: 3840, height: 2160),
              screen.backingScaleFactor == 1,
              NSRunningApplication.runningApplications(withBundleIdentifier: "dev.finepin.app").isEmpty else {
            throw RunnerError.desktopBlocked("window-parity preflight expected=authorized-macOS14.4-screen-recording-post-events-single-3840x2160-1x-no-existing-Finepin")
        }
        try StatusItemMenuE2E.requireDesktop()
        print("PREFLIGHT_PASS window-parity authorized=true screen=3840x2160 scale=1")
    }

    private static func runCopy(round: Int, fixture: RegionCaptureFixture, scene: WindowScene,
                                reference: NativeShadowReference, receiver: RegionCopyFixture,
                                desktop: DesktopOutputLedger, clipboard: ClipboardFixture,
                                artifacts: inout [Artifact]) throws {
        print("STEP_START name=window-output-parity round=\(round) kind=copy")
        try desktop.assertRestored()
        try clipboard.assertEmptyUnchanged()
        defer {
            do { try clipboard.restore() }
            catch { fputs("CLEANUP_FAILED window-copy clipboard=\(error)\n", stderr) }
            receiver.window.close()
        }
        let before = clipboard.cleanChangeCount
        receiver.receiver.prepare(palette: [
            .init(red: 220, green: 38, blue: 38), .init(red: 23, green: 182, blue: 77),
            .init(red: 23, green: 85, blue: 212), .init(red: 238, green: 191, blue: 27)
        ], origin: CGPoint(x: 220, y: 148))
        _ = try fixture.enterRegion(round: round)
        try fixture.clickWindow(at: scene.click, checkTarget: scene.checkOrder)
        let preview = try waitForControls(fixture: fixture, action: "output.copy", label: "Window screenshot canvas")
        try press(preview.button, menu: StatusMenu(process: fixture.process), step: "window-copy-toolbar") {
            try desktop.assertRestored()
            try clipboard.assertEmptyUnchanged()
        }
        try fixture.expectClosed()
        guard clipboard.changeCount == before + 1, NSPasteboard.general.types == [.png],
              let png = NSPasteboard.general.data(forType: .png) else {
            throw RunnerError.assertionFailed("window-copy expected=one-new-PNG-generation actual=changed-or-missing")
        }
        try clipboard.trackCopiedPNG(expectedChangeCount: before + 1, expectedPNG: png)
        receiver.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        guard receiver.window.isKeyWindow, NSApp.isActive, receiver.window.firstResponder === receiver.receiver,
              NSApp.sendAction(#selector(RegionPasteReceiver.paste(_:)), to: receiver.receiver, from: nil),
              receiver.receiver.pastedPNG == png else {
            throw RunnerError.assertionFailed("window-copy expected=foreground-receiver-and-matching-PNG actual=missing")
        }
        try verify(png, previewSize: preview.image.size, target: scene.target, reference: reference,
                   requireContentEdges: false)
        guard clipboard.changeCount == before + 1 else {
            throw RunnerError.assertionFailed("window-copy expected=unchanged-receipt actual=replaced")
        }
        try clipboard.restore()
        try clipboard.recordEmptyGeneration()
        receiver.window.close()
        try fixture.expectClosed()
        try desktop.assertRestored()
        artifacts.append(Artifact(kind: .copy, previewSize: preview.image.size, surface: try surface(from: png)))
        print("STEP_PASS name=window-copy-receiver bytes=\(png.count) clipboardBefore=\(before)")
    }

    private static func runSave(round: Int, fixture: RegionCaptureFixture, scene: WindowScene,
                                reference: NativeShadowReference, desktop: DesktopOutputLedger,
                                clipboard: ClipboardFixture,
                                artifacts: inout [Artifact]) throws {
        print("STEP_START name=window-output-parity round=\(round) kind=save")
        try desktop.assertRestored()
        try clipboard.assertEmptyUnchanged()
        _ = try fixture.enterRegion(round: round)
        try fixture.clickWindow(at: scene.click, checkTarget: scene.checkOrder)
        let preview = try waitForControls(fixture: fixture, action: "output.save", label: "Window screenshot canvas")
        try press(preview.button, menu: StatusMenu(process: fixture.process), step: "window-save-folder") {
            try desktop.assertRestored()
            try clipboard.assertEmptyUnchanged()
        }
        try fixture.expectClosed()
        let entry = try desktop.takeNewPNG(label: "window-save-folder")
        defer { desktop.cleanupOwned() }
        desktop.adopt(entry)
        try verify(entry.data, previewSize: preview.image.size, target: scene.target, reference: reference,
                   requireContentEdges: false)
        try desktop.remove(entry)
        try desktop.assertRestored()
        try clipboard.assertEmptyUnchanged()
        artifacts.append(Artifact(kind: .save, previewSize: preview.image.size, surface: try surface(from: entry.data)))
    }

    private static func runEditor(round: Int, fixture: RegionCaptureFixture, scene: WindowScene,
                                  reference: NativeShadowReference, desktop: DesktopOutputLedger,
                                  clipboard: ClipboardFixture,
                                  artifacts: inout [Artifact]) throws {
        print("STEP_START name=window-output-parity round=\(round) kind=editor")
        try desktop.assertRestored()
        try clipboard.assertEmptyUnchanged()
        _ = try fixture.enterRegion(round: round)
        try fixture.clickWindow(at: scene.click, checkTarget: scene.checkOrder)
        let preview = try waitForControls(fixture: fixture, action: "output.editor", label: "Window screenshot canvas")
        try press(preview.button, menu: StatusMenu(process: fixture.process), step: "window-editor-open") {
            try desktop.assertRestored()
            try clipboard.assertEmptyUnchanged()
        }
        let editorState = try waitForEditor(fixture: fixture, previewSize: preview.image.size)
        let editor = try waitForControls(fixture: fixture, action: "output.save", label: "Screenshot canvas",
                                         expectedWindow: editorState.window)
        try press(editor.button, menu: StatusMenu(process: fixture.process), step: "window-editor-save-folder") {
            try desktop.assertRestored()
            try clipboard.assertEmptyUnchanged()
        }
        try fixture.expectClosed()
        let entry = try desktop.takeNewPNG(label: "window-editor-save-folder")
        defer { desktop.cleanupOwned() }
        desktop.adopt(entry)
        try verify(entry.data, previewSize: preview.image.size, target: scene.target, reference: reference,
                   requireContentEdges: true)
        try desktop.remove(entry)
        try desktop.assertRestored()
        try clipboard.assertEmptyUnchanged()
        artifacts.append(Artifact(kind: .editor, previewSize: preview.image.size, surface: try surface(from: entry.data)))
    }

    private static func verify(_ png: Data, previewSize: CGSize, target: WindowCaptureTarget,
                               reference: NativeShadowReference, requireContentEdges: Bool) throws {
        try WindowPNG.verify(png, canvasSize: previewSize, target: target, requireContentEdges: requireContentEdges)
        try reference.verify(png)
        _ = try surface(from: png)
    }

    private static func surface(from png: Data) throws -> WindowOutputPixelSurface {
        let image = try RegionSavePNGE2E.decodePNG(png)
        let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: space, bitmapInfo: format),
              let data = context.data else {
            throw RunnerError.assertionFailed("window-parity expected=sRGB-raster actual=missing-context")
        }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self),
                                               count: image.width * image.height * 4))
        return try WindowOutputPixelSurface(width: image.width, height: image.height, rgba: bytes)
    }

    private static func waitForControls(fixture: RegionCaptureFixture, action: String,
                                        label: String, expectedWindow: AXUIElement? = nil) throws -> Controls {
        let menu = StatusMenu(process: fixture.process)
        return try menu.wait("window-parity-\(action)", expected: "focused window with one \(label) and enabled \(action)", seconds: 8) { actual -> Controls? in
            guard let focused = try menu.attribute(menu.application, kAXFocusedWindowAttribute, optional: true),
                  CFGetTypeID(focused) == AXUIElementGetTypeID() else {
                actual = "focused-window=missing"
                return nil
            }
            let window = focused as! AXUIElement
            let system = AXUIElementCreateSystemWide()
            let host = AXUIElementCreateApplication(getpid())
            let active = try menu.attribute(system, kAXFocusedApplicationAttribute, optional: true)
            let preview = label == "Window screenshot canvas"
            let activeOK = WindowOutputParityCore.acceptsActiveProcess(
                preview: preview,
                candidateActive: active.map({ CFEqual($0, menu.application) }) == true,
                hostActive: active.map({ CFEqual($0, host) }) == true,
                hostIsActive: NSApp.isActive)
            guard try menu.role(window) == kAXWindowRole,
                  expectedWindow.map({ CFEqual(window, $0) }) ?? true,
                  activeOK else {
                actual = "focused-window=wrong-role"
                return nil
            }
            var canvas: AXUIElement?
            var button: AXUIElement?
            var imageCount = 0
            var forbidden: [String] = []
            @MainActor func inspect(_ node: AXUIElement) throws {
                for child in try menu.children(node, allowLeaf: true) {
                    let identifier = try menu.attribute(child, kAXIdentifierAttribute, optional: true) as? String
                    if let identifier, ["selection.width", "selection.height", "selection.lock", "scroll"].contains(identifier) {
                        forbidden.append(identifier)
                    }
                    switch try menu.role(child) {
                    case kAXSheetRole:
                        throw RunnerError.desktopBlocked("window-parity expected=no-sheet actual=sheet")
                    case kAXImageRole:
                        imageCount += 1
                        if try menu.attribute(child, kAXDescriptionAttribute, optional: true) as? String == label {
                            guard canvas == nil else { throw RunnerError.assertionFailed("window-parity duplicate-canvas") }
                            canvas = child
                        }
                    case kAXButtonRole:
                        if identifier == action {
                            guard button == nil else { throw RunnerError.assertionFailed("window-parity duplicate-\(action)") }
                            button = child
                        }
                    default:
                        try inspect(child)
                    }
                }
            }
            try inspect(window)
            actual = "images=\(imageCount) canvas=\(canvas != nil) \(action)=\(button != nil) forbidden=\(forbidden)"
            guard forbidden.isEmpty, imageCount == 1, let canvas, let button,
                  let image = try menu.onScreen(canvas), let buttonFrame = try menu.onScreen(button),
                  let bounds = try menu.onScreen(window), bounds.contains(image), bounds.contains(buttonFrame),
                  !image.intersects(buttonFrame), try menu.attribute(button, kAXEnabledAttribute) as? Bool == true,
                  try menu.attribute(canvas, kAXWindowAttribute).map({ CFEqual($0, window) }) == true,
                  try menu.attribute(button, kAXWindowAttribute).map({ CFEqual($0, window) }) == true,
                  try menu.centerHits(button, frame: buttonFrame, actual: &actual) else { return nil }
            let verifiedImage = try fixture.verifyWindowCanvasHit(
                canvas, in: window, preview: preview, label: label)
            guard verifiedImage == image else {
                throw RunnerError.assertionFailed("window-canvas expected=stable-image-frame actual=changed")
            }
            return Controls(window: window, canvas: canvas, image: image, button: button, buttonFrame: buttonFrame)
        }
    }

    private static func waitForEditor(fixture: RegionCaptureFixture, previewSize: CGSize) throws
        -> (window: AXUIElement, size: CGSize) {
        let menu = StatusMenu(process: fixture.process)
        guard let width = Int(exactly: previewSize.width * fixture.scale),
              let height = Int(exactly: previewSize.height * fixture.scale) else {
            throw RunnerError.assertionFailed("window-editor expected=integral-preview actual=\(previewSize)")
        }
        let title = "Finepin Editor · \(width) × \(height) px"
        return try menu.wait("window-parity-editor", expected: "one focused editor \(title)", seconds: 8) { actual in
            let windows = try fixture.captureWindows()
            actual = "windows=\(windows.count)"
            guard windows.count == 1, let editor = windows.first,
                  try menu.attribute(editor, kAXTitleAttribute, optional: true) as? String == title,
                  try menu.attribute(menu.application, kAXFocusedWindowAttribute).map({ CFEqual($0, editor) }) == true,
                  try menu.attribute(menu.application, kAXFrontmostAttribute) as? Bool == true else { return nil }
            var canvas: AXUIElement?
            try findCanvas(editor, menu: menu, into: &canvas)
            guard let canvas else { return nil }
            let image = try fixture.verifyWindowCanvasHit(canvas, in: editor,
                                                         preview: false, label: "Screenshot canvas")
            guard try menu.centerHits(canvas, frame: image, actual: &actual) else { return nil }
            return (editor, image.size)
        }
    }

    private static func findCanvas(_ node: AXUIElement, menu: StatusMenu, into canvas: inout AXUIElement?) throws {
        for child in try menu.children(node, allowLeaf: true) {
            if try menu.role(child) == kAXImageRole,
               try menu.attribute(child, kAXDescriptionAttribute, optional: true) as? String == "Screenshot canvas" {
                guard canvas == nil else { throw RunnerError.assertionFailed("window-editor duplicate-canvas") }
                canvas = child
            } else {
                try findCanvas(child, menu: menu, into: &canvas)
            }
        }
    }

    private static func press(_ button: AXUIElement, menu: StatusMenu, step: String,
                              beforeAction: (() throws -> Void)? = nil) throws {
        guard try menu.attribute(button, kAXEnabledAttribute) as? Bool == true,
              AXUIElementSetMessagingTimeout(button, 4) == .success else {
            throw RunnerError.desktopBlocked("\(step) expected=enabled-button actual=unavailable")
        }
        try beforeAction?()
        let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
        try menu.checkAccess(result, operation: step)
        print("STEP_START name=\(step) AXPress=\(result.rawValue)")
        guard result == .success else {
            throw RunnerError.assertionFailed("\(step) expected=AXPress-success actual=\(result.rawValue)")
        }
    }
}

@MainActor
private final class OutputIsolation {
    let root: URL
    let desktop: URL
    let desktopFD: Int32
    let environment: [String: String]
    private let parentFD: Int32
    private let rootFD: Int32
    private let rootName: String
    private let parentDevice: dev_t
    private let parentInode: ino_t
    private let rootDevice: dev_t
    private let rootInode: ino_t
    private let desktopDevice: dev_t
    private let desktopInode: ino_t
    private var cleaned = false

    init() throws {
        var temporaryRoot = stat()
        guard lstat("/private/tmp", &temporaryRoot) == 0,
              temporaryRoot.st_mode & S_IFMT == S_IFDIR, temporaryRoot.st_uid == 0 else {
            throw RunnerError.desktopBlocked("window-parity expected=private-tmp actual=missing")
        }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        rootName = "DRUM7-C-W09-\(token)"
        root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(rootName, isDirectory: true)
        desktop = root.appendingPathComponent("Desktop", isDirectory: true)
        guard mkdir(root.path, 0o700) == 0 else {
            throw RunnerError.desktopBlocked("window-parity expected=private-isolation-directories actual=unavailable")
        }
        guard mkdir(desktop.path, 0o700) == 0 else {
            rmdir(root.path)
            throw RunnerError.desktopBlocked("window-parity expected=private-isolation-directories actual=unavailable")
        }
        let openedParent = open("/private/tmp", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if openedParent < 0 {
            rmdir(desktop.path); rmdir(root.path)
            throw RunnerError.desktopBlocked("window-parity expected=private-directory-fds actual=unavailable")
        }
        let openedRoot = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if openedRoot < 0 {
            rmdir(desktop.path); unlinkat(openedParent, rootName, AT_REMOVEDIR); close(openedParent)
            throw RunnerError.desktopBlocked("window-parity expected=private-directory-fds actual=unavailable")
        }
        let openedDesktop = open(desktop.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if openedDesktop < 0 {
            unlinkat(openedRoot, "Desktop", AT_REMOVEDIR); close(openedRoot)
            unlinkat(openedParent, rootName, AT_REMOVEDIR); close(openedParent)
            throw RunnerError.desktopBlocked("window-parity expected=private-directory-fds actual=unavailable")
        }
        var parentInfo = stat(), rootInfo = stat(), desktopInfo = stat()
        guard fstat(openedParent, &parentInfo) == 0, fstat(openedRoot, &rootInfo) == 0, fstat(openedDesktop, &desktopInfo) == 0,
              rootInfo.st_mode & 0o7777 == 0o700, desktopInfo.st_mode & 0o7777 == 0o700,
              rootInfo.st_uid == geteuid(), desktopInfo.st_uid == geteuid() else {
            close(openedDesktop); unlinkat(openedRoot, "Desktop", AT_REMOVEDIR); close(openedRoot)
            unlinkat(openedParent, rootName, AT_REMOVEDIR); close(openedParent)
            throw RunnerError.desktopBlocked("window-parity expected=private-owned-0700-directories actual=unverified")
        }
        parentFD = openedParent
        rootFD = openedRoot
        desktopFD = openedDesktop
        parentDevice = parentInfo.st_dev
        parentInode = parentInfo.st_ino
        rootDevice = rootInfo.st_dev
        rootInode = rootInfo.st_ino
        desktopDevice = desktopInfo.st_dev
        desktopInode = desktopInfo.st_ino
        environment = ["HOME": root.path, "CFFIXED_USER_HOME": root.path]
        print("OUTPUT_ISOLATION root=\(root.path) desktop=\(desktop.path) fd=\(desktopFD)")
    }

    func verifyFoundationDesktopResolution() throws {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        probe.arguments = ["--probe-desktop"]
        probe.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        let output = Pipe()
        probe.standardOutput = output
        probe.standardError = output
        do { try probe.run() } catch {
            throw RunnerError.desktopBlocked("window-parity expected=Foundation-home-probe actual=unavailable")
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while probe.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        guard !probe.isRunning else {
            probe.terminate()
            let drain = ProcessInfo.processInfo.systemUptime + 1
            while probe.isRunning, ProcessInfo.processInfo.systemUptime < drain {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
            }
            if probe.isRunning { kill(probe.processIdentifier, SIGKILL) }
            probe.waitUntilExit()
            throw RunnerError.desktopBlocked("window-parity expected=bounded-home-probe actual=timeout")
        }
        let observed = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard probe.terminationStatus == 0, observed == desktop.path else {
            throw RunnerError.desktopBlocked("window-parity expected=isolated-Desktop actual=\(observed ?? "missing")")
        }
        print("OUTPUT_ISOLATION_PASS foundationDesktop=\(observed ?? "missing")")
    }

    func cleanup() throws {
        guard !cleaned else { return }
        defer { cleaned = true }
        var rootInfo = stat()
        var parentNow = stat(), desktopNow = stat()
        guard fstat(parentFD, &parentNow) == 0, parentNow.st_dev == parentDevice, parentNow.st_ino == parentInode,
              fstat(rootFD, &rootInfo) == 0, rootInfo.st_dev == rootDevice, rootInfo.st_ino == rootInode,
              fstat(desktopFD, &desktopNow) == 0, desktopNow.st_dev == desktopDevice, desktopNow.st_ino == desktopInode,
              WindowOutputParityCore.canFinalizeIsolation(
                rootEntries: Set((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []),
                desktopEntries: Set((try? FileManager.default.contentsOfDirectory(atPath: desktop.path)) ?? [])) else {
            close(desktopFD); close(rootFD); close(parentFD)
            throw RunnerError.assertionFailed("CLEANUP_FAILED window-parity isolation=unknown-or-nonempty")
        }
        guard unlinkat(rootFD, "Desktop", AT_REMOVEDIR) == 0,
              unlinkat(parentFD, rootName, AT_REMOVEDIR) == 0 else {
            close(desktopFD); close(rootFD); close(parentFD)
            throw RunnerError.assertionFailed("CLEANUP_FAILED window-parity isolation=remove-private-root")
        }
        print("CLEANUP_PASS window-parity private-output-root")
        close(desktopFD); close(rootFD); close(parentFD)
    }
}

@MainActor
private final class DesktopOutputLedger {
    struct Entry {
        let name: String
        let device: dev_t
        let inode: ino_t
        let data: Data
    }

    private let isolation: OutputIsolation
    private var owned: [String: Entry] = [:]

    init(isolation: OutputIsolation) throws {
        self.isolation = isolation
        guard try contents().isEmpty else {
            throw RunnerError.desktopBlocked("window-parity expected=empty-private-desktop actual=nonempty")
        }
    }

    func takeNewPNG(label: String) throws -> Entry {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        var last = "missing"
        while ProcessInfo.processInfo.systemUptime < deadline {
            let new = try contents()
            last = "new=\(new.sorted())"
            switch WindowOutputParityCore.decideOutput(entries: new) {
            case .ready(let name):
                let entry = try read(name: name)
                print("STEP_OBSERVED name=\(label)-folder file=\(name) bytes=\(entry.data.count) fd=\(isolation.desktopFD)")
                return entry
            case .reject:
                throw RunnerError.desktopBlocked("\(label) expected=one-owned-private-PNG actual=\(last)")
            case .wait:
                break
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        throw RunnerError.desktopBlocked("\(label) expected=one-owned-private-PNG actual=\(last)")
    }

    func adopt(_ entry: Entry) { owned[entry.name] = entry }

    func remove(_ entry: Entry) throws {
        guard let current = owned[entry.name], current.data == entry.data else {
            throw RunnerError.assertionFailed("CLEANUP_FAILED private-desktop expected=owned-unchanged-file actual=replaced")
        }
        let observed = try read(name: current.name)
        guard WindowOutputParityCore.matchesOwnedFile(
            expectedDevice: Int64(current.device), expectedInode: UInt64(current.inode), expectedData: current.data,
            actualDevice: Int64(observed.device), actualInode: UInt64(observed.inode), actualData: observed.data) else {
            throw RunnerError.assertionFailed("CLEANUP_FAILED private-desktop expected=owned-unchanged-file actual=replaced")
        }
        guard unlinkat(isolation.desktopFD, current.name, 0) == 0 else {
            throw RunnerError.assertionFailed("CLEANUP_FAILED private-desktop expected=unlink-owned-file actual=errno-\(errno)")
        }
        owned.removeValue(forKey: current.name)
        try assertRestored()
    }

    func assertRestored() throws {
        guard owned.isEmpty, try contents().isEmpty else {
            throw RunnerError.assertionFailed("CLEANUP_FAILED private-desktop expected=empty actual=changed")
        }
        print("CLEANUP_PASS private-desktop-empty")
    }

    func cleanupOwned() {
        for (_, entry) in owned {
            guard let current = try? read(name: entry.name),
                  WindowOutputParityCore.matchesOwnedFile(
                    expectedDevice: Int64(entry.device), expectedInode: UInt64(entry.inode), expectedData: entry.data,
                    actualDevice: Int64(current.device), actualInode: UInt64(current.inode), actualData: current.data) else { continue }
            _ = unlinkat(isolation.desktopFD, entry.name, 0)
        }
        owned.removeAll()
    }

    private func contents() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: isolation.desktop.path)).subtracting([".DS_Store"])
    }

    private func read(name: String) throws -> Entry {
        let fd = openat(isolation.desktopFD, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw RunnerError.assertionFailed("private-desktop expected=open-owned-file actual=errno-\(errno)") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw RunnerError.assertionFailed("private-desktop expected=single-regular-file actual=unverified")
        }
        let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() ?? Data()
        guard !data.isEmpty, WindowOutputParityCore.isCompletePNG(data) else {
            throw RunnerError.assertionFailed("private-desktop expected=complete-PNG actual=invalid")
        }
        return Entry(name: name, device: info.st_dev, inode: info.st_ino, data: data)
    }
}
