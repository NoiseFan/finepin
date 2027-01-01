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
        var artifacts: [Artifact] = []
        var desktop: DesktopOutputLedger?
        var completed = false
        defer {
            desktop?.cleanupOwned()
            if !completed, let desktop {
                do { try desktop.assertRestored() }
                catch { fputs("CLEANUP_FAILED window-parity desktop=\(error)\n", stderr) }
            }
        }
        try RegionCaptureFixture.withCandidate(appURL: appURL, guardedSavePanel: true, strictCleanup: true,
                                               afterExit: { directory in
            try RegionSavePNGE2E.checkDirectory(directory, previous: [:], newName: nil)
            guard let desktop else {
                throw RunnerError.assertionFailed("window-parity expected=desktop-ledger actual=missing")
            }
            try desktop.assertRestored()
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
            desktop = try DesktopOutputLedger()
            guard let desktop else { throw RunnerError.assertionFailed("window-parity expected=desktop-ledger actual=missing") }
            try WindowScene.withWindows(fixture, buttonlessTarget: true) { scene in
                let reference = try NativeShadowCapture.reference(for: scene, fixture: fixture)
                guard let screen = NSScreen.screens.first else {
                    throw RunnerError.desktopBlocked("window-parity expected=primary-display actual=missing")
                }
                let receiver = RegionCopyFixture(screen: screen)
                try runCopy(round: 1, fixture: fixture, scene: scene, reference: reference,
                            receiver: receiver, artifacts: &artifacts)
                try runSave(round: 2, fixture: fixture, scene: scene, reference: reference,
                            desktop: desktop, artifacts: &artifacts)
                try runEditor(round: 3, fixture: fixture, scene: scene, reference: reference,
                              desktop: desktop, artifacts: &artifacts)
            }
        }
        completed = true
    }

    private static func runCopy(round: Int, fixture: RegionCaptureFixture, scene: WindowScene,
                                reference: NativeShadowReference, receiver: RegionCopyFixture,
                                artifacts: inout [Artifact]) throws {
        print("STEP_START name=window-output-parity round=\(round) kind=copy")
        guard NSPasteboard.general.pasteboardItems?.isEmpty == true else {
            throw RunnerError.desktopBlocked("window-copy expected=empty-isolated-clipboard actual=occupied")
        }
        let clipboard = ClipboardFixture()
        defer {
            do { try clipboard.restore() }
            catch { fputs("CLEANUP_FAILED window-copy clipboard=\(error)\n", stderr) }
            receiver.window.orderOut(nil)
        }
        let before = try clipboard.seed()
        receiver.receiver.prepare(palette: [
            .init(red: 220, green: 38, blue: 38), .init(red: 23, green: 182, blue: 77),
            .init(red: 23, green: 85, blue: 212), .init(red: 238, green: 191, blue: 27)
        ], origin: CGPoint(x: 220, y: 148))
        _ = try fixture.enterRegion(round: round)
        try fixture.clickWindow(at: scene.click, checkTarget: scene.checkOrder)
        let preview = try waitForControls(fixture: fixture, action: "output.copy", label: "Window screenshot canvas")
        try press(preview.button, menu: StatusMenu(process: fixture.process), step: "window-copy-toolbar")
        try fixture.expectClosed()
        receiver.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        guard receiver.window.isKeyWindow, NSApp.isActive, receiver.window.firstResponder === receiver.receiver,
              NSApp.sendAction(#selector(RegionPasteReceiver.paste(_:)), to: receiver.receiver, from: nil),
              clipboard.changeCount == before + 1, let png = receiver.receiver.pastedPNG else {
            throw RunnerError.assertionFailed("window-copy expected=foreground-receiver-and-one-new-PNG actual=missing")
        }
        let copiedChangeCount = clipboard.changeCount
        guard copiedChangeCount == before + 1 else {
            throw RunnerError.assertionFailed("window-copy expected=stable-change-count actual=\(copiedChangeCount - before)")
        }
        try verify(png, previewSize: preview.image.size, target: scene.target, reference: reference,
                   requireContentEdges: false)
        guard clipboard.changeCount == copiedChangeCount else {
            throw RunnerError.assertionFailed("window-copy expected=unchanged-receipt actual=replaced")
        }
        clipboard.trackCopiedPNG()
        try clipboard.restore()
        receiver.window.orderOut(nil)
        try fixture.expectClosed()
        artifacts.append(Artifact(kind: .copy, previewSize: preview.image.size, surface: try surface(from: png)))
        print("STEP_PASS name=window-copy-receiver bytes=\(png.count) clipboardBefore=\(before)")
    }

    private static func runSave(round: Int, fixture: RegionCaptureFixture, scene: WindowScene,
                                reference: NativeShadowReference, desktop: DesktopOutputLedger,
                                artifacts: inout [Artifact]) throws {
        print("STEP_START name=window-output-parity round=\(round) kind=save")
        _ = try fixture.enterRegion(round: round)
        try fixture.clickWindow(at: scene.click, checkTarget: scene.checkOrder)
        let preview = try waitForControls(fixture: fixture, action: "output.save", label: "Window screenshot canvas")
        try press(preview.button, menu: StatusMenu(process: fixture.process), step: "window-save-folder")
        try fixture.expectClosed()
        let entry = try desktop.takeNewPNG(label: "window-save-folder")
        defer { desktop.cleanupOwned() }
        try verify(entry.data, previewSize: preview.image.size, target: scene.target, reference: reference,
                   requireContentEdges: false)
        desktop.adopt(entry)
        try desktop.remove(entry)
        artifacts.append(Artifact(kind: .save, previewSize: preview.image.size, surface: try surface(from: entry.data)))
    }

    private static func runEditor(round: Int, fixture: RegionCaptureFixture, scene: WindowScene,
                                  reference: NativeShadowReference, desktop: DesktopOutputLedger,
                                  artifacts: inout [Artifact]) throws {
        print("STEP_START name=window-output-parity round=\(round) kind=editor")
        _ = try fixture.enterRegion(round: round)
        try fixture.clickWindow(at: scene.click, checkTarget: scene.checkOrder)
        let preview = try waitForControls(fixture: fixture, action: "output.editor", label: "Window screenshot canvas")
        try press(preview.button, menu: StatusMenu(process: fixture.process), step: "window-editor-open")
        _ = try waitForEditor(fixture: fixture, previewSize: preview.image.size)
        let editor = try waitForControls(fixture: fixture, action: "output.save", label: "Screenshot canvas")
        try press(editor.button, menu: StatusMenu(process: fixture.process), step: "window-editor-save-folder")
        try fixture.expectClosed()
        let entry = try desktop.takeNewPNG(label: "window-editor-save-folder")
        defer { desktop.cleanupOwned() }
        try verify(entry.data, previewSize: preview.image.size, target: scene.target, reference: reference,
                   requireContentEdges: true)
        desktop.adopt(entry)
        try desktop.remove(entry)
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
                                        label: String) throws -> Controls {
        let menu = StatusMenu(process: fixture.process)
        return try menu.wait("window-parity-\(action)", expected: "focused window with one \(label) and enabled \(action)", seconds: 8) { actual -> Controls? in
            guard let focused = try menu.attribute(menu.application, kAXFocusedWindowAttribute, optional: true),
                  CFGetTypeID(focused) == AXUIElementGetTypeID() else {
                actual = "focused-window=missing"
                return nil
            }
            let window = focused as! AXUIElement
            guard try menu.role(window) == kAXWindowRole else {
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
                  try menu.centerHits(canvas, frame: image, actual: &actual),
                  try menu.centerHits(button, frame: buttonFrame, actual: &actual) else { return nil }
            return Controls(window: window, canvas: canvas, image: image, button: button, buttonFrame: buttonFrame)
        }
    }

    private static func waitForEditor(fixture: RegionCaptureFixture, previewSize: CGSize) throws -> CGSize {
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
            guard let canvas, let image = try menu.onScreen(canvas),
                  try menu.centerHits(canvas, frame: image, actual: &actual) else { return nil }
            return image.size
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

    private static func press(_ button: AXUIElement, menu: StatusMenu, step: String) throws {
        guard try menu.attribute(button, kAXEnabledAttribute) as? Bool == true,
              AXUIElementSetMessagingTimeout(button, 4) == .success else {
            throw RunnerError.desktopBlocked("\(step) expected=enabled-button actual=unavailable")
        }
        let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
        try menu.checkAccess(result, operation: step)
        print("STEP_START name=\(step) AXPress=\(result.rawValue)")
        guard result == .success else {
            throw RunnerError.assertionFailed("\(step) expected=AXPress-success actual=\(result.rawValue)")
        }
    }
}

@MainActor
private final class DesktopOutputLedger {
    struct Entry {
        let name: String
        let url: URL
        let device: dev_t
        let inode: ino_t
        let data: Data
    }

    private let directory = URL.desktopDirectory
    private let baseline: Set<String>
    private var owned: [String: Entry] = [:]

    init() throws {
        let current = try Self.contents(at: URL.desktopDirectory)
        guard current.isEmpty else {
            throw RunnerError.desktopBlocked("window-parity expected=empty-desktop actual=\(current.count)-entries")
        }
        baseline = current
    }

    func takeNewPNG(label: String) throws -> Entry {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        var last = "missing"
        while ProcessInfo.processInfo.systemUptime < deadline {
            let current = try Self.contents(at: directory)
            let new = current.subtracting(baseline)
            last = "new=\(new.sorted())"
            if new.count == 1, let name = new.first,
               name.wholeMatch(of: /^Finepin-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{6}(?:-[0-9]+)?\.png$/) != nil {
                let url = directory.appendingPathComponent(name)
                let (device, inode) = try Self.identity(of: url)
                let data = try Data(contentsOf: url)
                guard !data.isEmpty else { throw RunnerError.assertionFailed("\(label) expected=nonempty-PNG actual=empty") }
                let entry = Entry(name: name, url: url, device: device, inode: inode, data: data)
                print("STEP_OBSERVED name=\(label)-folder file=\(name) bytes=\(data.count)")
                return entry
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        throw RunnerError.desktopBlocked("\(label) expected=one-owned-Finepin-PNG actual=\(last)")
    }

    func adopt(_ entry: Entry) {
        owned[entry.name] = entry
    }

    func remove(_ entry: Entry) throws {
        guard let current = owned[entry.name], current.data == entry.data,
              try Self.identity(of: current.url) == (current.device, current.inode),
              try Data(contentsOf: current.url) == current.data else {
            throw RunnerError.assertionFailed("CLEANUP_FAILED desktop expected=owned-unchanged-file actual=replaced")
        }
        try FileManager.default.removeItem(at: current.url)
        owned.removeValue(forKey: entry.name)
        guard try Self.contents(at: directory) == baseline else {
            throw RunnerError.assertionFailed("CLEANUP_FAILED desktop expected=baseline actual=changed")
        }
    }

    func assertRestored() throws {
        guard owned.isEmpty, try Self.contents(at: directory) == baseline else {
            throw RunnerError.assertionFailed("CLEANUP_FAILED desktop expected=baseline actual=changed")
        }
        print("CLEANUP_PASS desktop-baseline-restored")
    }

    func cleanupOwned() {
        for (_, entry) in owned {
            guard let identity = try? Self.identity(of: entry.url),
                  identity.0 == entry.device, identity.1 == entry.inode,
                  (try? Data(contentsOf: entry.url)) == entry.data else { continue }
            try? FileManager.default.removeItem(at: entry.url)
        }
        owned.removeAll()
    }

    private static func contents(at directory: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)).subtracting([".DS_Store"])
    }

    private static func identity(of url: URL) throws -> (dev_t, ino_t) {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw RunnerError.assertionFailed("desktop-file expected=single-regular-file actual=unverified")
        }
        return (info.st_dev, info.st_ino)
    }
}
