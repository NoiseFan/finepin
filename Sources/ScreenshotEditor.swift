import AppKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class ScreenshotEditor: NSObject, NSWindowDelegate {
    private let source: EditorSource
    private let directory: URL
    private let clipboard: NSPasteboard
    private let canvas = EditorCanvas()
    private let repin: ((EditorDocument) -> Bool)?
    private lazy var outputs = ShotToolbar(contents: .pinOutputs) { [weak self] in self?.perform($0) }
    private lazy var toolbar = ShotToolbar(contents: repin == nil ? .editorActions : .pinEditor) { [weak self] action in
        self?.perform(action)
    }
    private lazy var styles = ShapeStyleControls(compact: false) { [weak self] in self?.canvas.setStyle($0) }
    private let window: NSWindow
    private var coordinator: EditorHandoffCoordinator
    private var closed = false
    private var prepared = false
    private weak var initialTarget: NSView?
    private var observedInitialFocus = false
    private var savePanel: NSSavePanel?
    var onClose: (() -> Void)?

    init(source: EditorSource, directory: URL, clipboard: NSPasteboard, screen: NSScreen?,
         repin action: ((EditorDocument) -> Bool)? = nil) {
        self.repin = source.surface == .pin ? action : nil
        coordinator = EditorHandoffCoordinator(expectedSource: source.surface)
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
        window.contentMinSize = NSSize(width: max(420, toolbar.preferredSize.width + 16), height: 240)
        window.title = String(localized: "editor.title") + " · \(source.crop.width) × \(source.crop.height) px"
        window.initialFirstResponder = canvas
        canvas.textBoard = clipboard
        styles.tracking = { [weak self] in self?.canvas.styleTracking($0) }
        canvas.setAccessibilityElement(true)
        canvas.setAccessibilityRole(.image)
        canvas.setAccessibilityLabel(String(localized: "editor.canvas"))
        canvas.onAction = { [weak self] in self?.perform($0) }
        canvas.onChange = { [weak self] in self?.updateToolbar() }
        let content = window.contentView!
        let footer = repin == nil ? toolbar : outputs
        for view in [canvas, toolbar, styles] + (repin == nil ? [] : [outputs]) {
            content.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.topAnchor.constraint(equalTo: repin == nil ? content.topAnchor : toolbar.bottomAnchor),
            canvas.bottomAnchor.constraint(equalTo: styles.topAnchor, constant: -10),
            styles.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            styles.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
            toolbar.widthAnchor.constraint(equalToConstant: toolbar.preferredSize.width),
            toolbar.heightAnchor.constraint(equalToConstant: toolbar.preferredSize.height),
            toolbar.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12)
        ])
        if repin != nil {
            NSLayoutConstraint.activate([
                toolbar.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
                outputs.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                outputs.widthAnchor.constraint(equalToConstant: outputs.preferredSize.width),
                outputs.heightAnchor.constraint(equalToConstant: outputs.preferredSize.height)
            ])
        }
    }

    func bringForward() {
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        if !prepared, let draft = source.draft {
            window.contentView?.layoutSubtreeIfNeeded()
            canvas.document = EditorDocument(crop: source.crop, scale: source.scale,
                                             mosaic: source.mosaic, offset: CGPoint(x: source.selection.x, y: source.selection.y))
            canvas.document?.markup = source.markup
            canvas.beginText(draft)
        }
        if !prepared {
            initialTarget = canvas.inputTarget
            window.initialFirstResponder = initialTarget
            canvas.beforeTextCommit = { [weak self] in self?.observeFocus() }
            prepared = true
        }
        if window.attachedSheet == nil { window.makeFirstResponder(canvas.inputTarget) }
        observeFocus()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // Activation of a menu-bar application can arrive after the window
        // opens. Route that initial key transition to the pending text view.
        if case .idle = coordinator.phase, let initialTarget, initialTarget === canvas.inputTarget {
            window.makeFirstResponder(initialTarget)
        }
        observeFocus()
    }

    var focusState: String {
        "active=\(NSApp.isActive) key=\(window.isKeyWindow) visible=\(window.isVisible) input=\(window.firstResponder === canvas.inputTarget)"
    }

    private func observeFocus() {
        if prepared, let initialTarget, window.firstResponder === initialTarget,
           window.isVisible, window.isKeyWindow, NSApp.isActive {
            observedInitialFocus = true
        }
    }

    var focused: Bool {
        observeFocus()
        return observedInitialFocus && !closed && NSApp.isActive && window.isVisible
            && window.isKeyWindow && window.firstResponder === canvas.inputTarget
    }

    func accept(sourceDismissed: Bool) throws {
        let handoff = try source.handoff(sourceDismissed: sourceDismissed, destinationFocused: focused)
        switch coordinator.transition(handoff) {
        case .ready(let accepted):
            var document = try EditorDocument(source: source, accepted: accepted)
            // A focused draft may already have been edited, committed or
            // undone in the run-loop turn before handoff acknowledgement.
            if let staged = canvas.document { document.markup = staged.markup }
            canvas.document = document
            canvas.beforeTextCommit = nil
            initialTarget = nil
            window.initialFirstResponder = canvas
            window.invalidateCursorRects(for: canvas)
            updateToolbar()
        case .failed(let error): throw error
        }
    }

    private func updateToolbar() {
        guard let document = canvas.document else { return }
        let composing = canvas.textInput?.hasMarkedText() == true
        styles.update(canvas.currentStyle, tool: document.markup.tool)
        styles.isHidden = !canvas.toolActive
        toolbar.update(state: ShotToolbarState(selectedTool: canvas.selectedTool,
                                               canUndo: !composing && (canvas.dirtyText || document.canUndo),
                                               canRedo: !composing && !canvas.dirtyText && document.canRedo,
                                               canOutput: !canvas.drawing && !composing))
        if repin != nil { outputs.update(state: toolbar.state) }
    }

    private func perform(_ action: ShotToolbarAction) {
        guard !closed, window.attachedSheet == nil, savePanel == nil else { return }
        if action == .cancel {
            window.close()
            return
        }
        guard canvas.document != nil, !(action == .redo && canvas.dirtyText), canvas.finishText() else { return }
        window.makeFirstResponder(canvas)
        switch action {
        case .tool(let tool): canvas.select(tool)
        case .undo:
            canvas.cancelStroke()
            canvas.document?.undo()
        case .redo:
            canvas.cancelStroke()
            canvas.document?.redo()
        case .pin:
            guard !canvas.drawing, let document = canvas.document, let repin else { return }
            if repin(document) { window.close() }
            else {
                let alert = NSAlert()
                alert.messageText = String(localized: "pin.failure")
                alert.beginSheetModal(for: window)
            }
        case .output(let output):
            guard !canvas.drawing else { return }
            deliver(output)
        default: return
        }
        updateToolbar()
    }

    private func deliver(_ output: ShotToolbarOutput) {
        guard let png = canvas.document?.outputPNG() else {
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

extension EditorDocument {
    func outputPNG() -> Data? {
        guard let png = renderedImage()?.screenshotPNG() else { return nil }
        return markup.hasMosaic ? ScreenshotFile.rasterOnlyPNG(png) : png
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
