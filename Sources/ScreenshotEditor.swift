import AppKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class ScreenshotEditor: NSObject, NSWindowDelegate {
    private let source: EditorSource
    private let directory: URL
    private let clipboard: NSPasteboard
    private let canvas = EditorCanvas()
    private lazy var toolbar = ShotToolbar(contents: .editorActions) { [weak self] action in
        self?.perform(action)
    }
    private lazy var styles = RectangleStyleControls(compact: false) { [weak self] in self?.canvas.setStyle($0) }
    private let window: NSWindow
    private var coordinator = EditorHandoffCoordinator()
    private var closed = false
    private var savePanel: NSSavePanel?
    var onClose: (() -> Void)?

    init(source: EditorSource, directory: URL, clipboard: NSPasteboard, screen: NSScreen?) {
        self.source = source
        self.directory = directory
        self.clipboard = clipboard
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 960, height: 720)
        let width = min(max(CGFloat(source.crop.width) + 40, 560), area.width * 0.9)
        let height = min(max(CGFloat(source.crop.height) + 144, 420), area.height * 0.85)
        let frame = CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        super.init()
        window.delegate = self
        window.identifier = NSUserInterfaceItemIdentifier("screenshot.editor")
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 360, height: 240)
        window.title = String(localized: "editor.title") + " · \(source.crop.width) × \(source.crop.height) px"
        window.initialFirstResponder = canvas
        canvas.setAccessibilityElement(true)
        canvas.setAccessibilityRole(.image)
        canvas.setAccessibilityLabel(String(localized: "editor.canvas"))
        canvas.onAction = { [weak self] in self?.perform($0) }
        canvas.onChange = { [weak self] in self?.updateToolbar() }
        let content = window.contentView!
        for view in [canvas, toolbar, styles] {
            content.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.topAnchor.constraint(equalTo: content.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: styles.topAnchor, constant: -10),
            styles.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            styles.bottomAnchor.constraint(equalTo: toolbar.topAnchor, constant: -8),
            toolbar.widthAnchor.constraint(equalToConstant: toolbar.preferredSize.width),
            toolbar.heightAnchor.constraint(equalToConstant: toolbar.preferredSize.height),
            toolbar.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            toolbar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12)
        ])
    }

    func bringForward() {
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if window.attachedSheet == nil { window.makeFirstResponder(canvas) }
    }

    var focused: Bool {
        !closed && NSApp.isActive && window.isVisible && window.isKeyWindow && window.firstResponder === canvas
    }

    func accept(sourceDismissed: Bool) throws {
        let handoff = try source.handoff(sourceDismissed: sourceDismissed, destinationFocused: focused)
        switch coordinator.transition(handoff) {
        case .ready(let accepted):
            canvas.document = try EditorDocument(source: source, accepted: accepted)
            window.invalidateCursorRects(for: canvas)
            updateToolbar()
        case .failed(let error): throw error
        }
    }

    private func updateToolbar() {
        guard let document = canvas.document else { return }
        styles.update(document.markup.style)
        styles.isHidden = !canvas.toolActive
        toolbar.update(state: ShotToolbarState(selectedTool: canvas.toolActive ? .rectangle : nil,
                                               canUndo: document.canUndo,
                                               canRedo: document.canRedo,
                                               canOutput: !canvas.drawing))
    }

    private func perform(_ action: ShotToolbarAction) {
        guard !closed, window.attachedSheet == nil, savePanel == nil else { return }
        if action == .cancel {
            window.close()
            return
        }
        guard canvas.document != nil else { return }
        window.makeFirstResponder(canvas)
        switch action {
        case .tool(.rectangle): canvas.toolActive.toggle()
        case .undo:
            canvas.cancelStroke()
            canvas.document?.undo()
        case .redo:
            canvas.cancelStroke()
            canvas.document?.redo()
        case .output(let output):
            guard !canvas.drawing else { return }
            deliver(output)
        default: return
        }
        updateToolbar()
    }

    private func deliver(_ output: ShotToolbarOutput) {
        guard let image = canvas.document?.renderedImage(), let png = image.screenshotPNG() else {
            presentFailure(output)
            return
        }
        switch output {
        case .save:
            do {
                try ScreenshotFile.saveNewPNG(png, in: directory)
                window.close()
            } catch { presentFailure(output) }
        case .saveAs:
            let panel = NSSavePanel()
            savePanel = panel
            panel.title = String(localized: "capture.save.title")
            panel.nameFieldStringValue = ScreenshotFile.filename()
            panel.allowedContentTypes = [.png]
            panel.canCreateDirectories = true
            panel.beginSheetModal(for: window) { [weak self, weak panel] response in
                guard let self, !self.closed, let panel, self.savePanel === panel else { return }
                self.savePanel = nil
                guard response == .OK, let url = panel.url else {
                    self.window.makeFirstResponder(self.canvas)
                    return
                }
                do {
                    try png.write(to: url, options: .atomic)
                    self.window.close()
                } catch { self.presentFailure(.saveAs) }
            }
        case .copy:
            clipboard.clearContents()
            if clipboard.setData(png, forType: .png) { window.close() } else { presentFailure(.copy) }
        case .editor: break
        }
    }

    private func presentFailure(_ output: ShotToolbarOutput) {
        let alert = NSAlert()
        alert.messageText = output == .copy ? String(localized: "capture.copy.failure.title")
            : String(localized: "capture.save.failure.title")
        alert.informativeText = String(localized: "editor.output.failure")
        alert.addButton(withTitle: output == .copy ? String(localized: "capture.copy.failure.retry")
            : String(localized: "toolbar.saveAs"))
        alert.addButton(withTitle: String(localized: "editor.continue")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, !self.closed else { return }
            self.window.makeFirstResponder(self.canvas)
            if response == .alertFirstButtonReturn { self.deliver(output == .copy ? .copy : .saveAs) }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if canvas.drawing { canvas.cancelStroke() }
    }

    func windowWillClose(_ notification: Notification) {
        closed = true
        savePanel?.cancel(nil)
        savePanel = nil
        onClose?()
        onClose = nil
    }

    func discard() {
        onClose = nil
        window.close()
    }
}

extension CGImage {
    func screenshotPNG() -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, self, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
