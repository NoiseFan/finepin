import AppKit
import UniformTypeIdentifiers

@MainActor
final class ScreenshotEditor: NSObject, NSWindowDelegate {
    private let source: EditorSource
    private let directory: URL
    private let clipboard: NSPasteboard
    private let canvas = EditorCanvas()
    private let repin: ((EditorDocument) -> Bool)?
    private lazy var outputs = ShotToolbar(contents: repin == nil ? .editorExports : .pinOutputs) { [weak self] in
        self?.perform($0)
    }
    private lazy var history = ShotToolbar(contents: .editorHistory) { [weak self] in self?.perform($0) }
    private lazy var toolbar = ShotToolbar(contents: repin == nil ? .editorTools : .pinEditor) { [weak self] action in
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
         longImage: Bool = false, repin action: ((EditorDocument) -> Bool)? = nil) {
        self.repin = source.surface == .pin ? action : nil
        coordinator = EditorHandoffCoordinator(expectedSource: source.surface)
        self.source = source
        self.directory = directory
        self.clipboard = clipboard
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 960, height: 720)
        var mask: NSWindow.StyleMask = [.titled, .closable, .resizable, .miniaturizable]
        let size: CGSize
        if repin == nil {
            mask.insert(.fullSizeContentView)
            size = ScreenshotEditorLayout.initialSize(in: area.size)
        } else {
            size = CGSize(width: min(max(CGFloat(source.crop.width) + 40, 560), max(420, area.width * 0.9)),
                          height: min(max(CGFloat(source.crop.height) + 144, 420), area.height * 0.85))
        }
        let frame = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
        window = NSWindow(contentRect: frame, styleMask: mask, backing: .buffered, defer: false)
        super.init()
        window.delegate = self
        window.identifier = NSUserInterfaceItemIdentifier("screenshot.editor")
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 420, height: 240)
        window.title = String(localized: "editor.title") + " · \(source.crop.width) × \(source.crop.height) px"
        window.initialFirstResponder = canvas
        canvas.textBoard = clipboard
        styles.tracking = { [weak self] in self?.canvas.styleTracking($0) }
        canvas.setAccessibilityElement(true)
        canvas.setAccessibilityRole(.image)
        canvas.setAccessibilityLabel(String(localized: "editor.canvas"))
        canvas.onAction = { [weak self] in self?.perform($0) }
        canvas.onChange = { [weak self] in self?.updateToolbar() }
        let viewport = LongImageScrollView.container(for: canvas, source: source, enabled: longImage)
        if repin == nil {
            window.appearance = NSAppearance(named: .darkAqua)
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.titleVisibility = .hidden
            window.setAccessibilityTitle(window.title)
            window.standardWindowButton(.closeButton)?.setAccessibilityIdentifier("cancel")
            window.backgroundColor = NSColor(srgbRed: 29 / 255, green: 31 / 255, blue: 30 / 255, alpha: 1)
            // On macOS 14+ the dirty rect can include the entire content view.
            // Keep the canvas and its subviews from painting over the toolbar.
            canvas.clipsToBounds = true
            canvas.canvasBackground = NSColor(srgbRed: 36 / 255, green: 38 / 255, blue: 37 / 255, alpha: 1)
            styles.useEditorRow()
            window.contentView = ScreenshotEditorContent(size: size, title: window.title, viewport: viewport,
                                                         tools: toolbar, styles: styles, history: history, outputs: outputs)
        } else {
            installPinEditor(viewport)
        }
    }

    private func installPinEditor(_ viewport: NSView) {
        let content = window.contentView!
        for view in [viewport, toolbar, styles, outputs] {
            content.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        toolbar.fitEditorWidth(in: content)
        NSLayoutConstraint.activate([
            viewport.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            viewport.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            viewport.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            viewport.bottomAnchor.constraint(equalTo: styles.topAnchor, constant: -10),
            styles.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            styles.bottomAnchor.constraint(equalTo: outputs.topAnchor, constant: -8),
            toolbar.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            outputs.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            toolbar.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            outputs.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            outputs.widthAnchor.constraint(equalToConstant: outputs.preferredSize.width),
            outputs.heightAnchor.constraint(equalToConstant: outputs.preferredSize.height)
        ])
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
        let nextStep = document.markup.nextStepNumber ?? Int.max
        styles.update(canvas.currentStyle, tool: document.markup.tool,
                      number: document.markup.selectedStep?.step?.number ?? nextStep)
        styles.isHidden = !canvas.toolActive
        toolbar.update(state: ShotToolbarState(selectedTool: canvas.selectedTool, nextStep: nextStep,
                                               canUndo: !composing && (canvas.dirtyText || document.canUndo),
                                               canRedo: !composing && !canvas.dirtyText && document.canRedo,
                                               canOutput: !canvas.drawing && !composing))
        if repin == nil { history.update(state: toolbar.state) }
        outputs.update(state: toolbar.state)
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

@MainActor
private final class ScreenshotEditorContent: NSView {
    private let caption: NSTextField
    private let viewport: NSView
    private let tools: ShotToolbar
    private let styles: ShapeStyleControls
    private let history: ShotToolbar
    private let outputs: ShotToolbar

    init(size: CGSize, title: String, viewport: NSView, tools: ShotToolbar,
         styles: ShapeStyleControls, history: ShotToolbar, outputs: ShotToolbar) {
        caption = NSTextField(labelWithString: title)
        self.viewport = viewport
        self.tools = tools
        self.styles = styles
        self.history = history
        self.outputs = outputs
        super.init(frame: CGRect(origin: .zero, size: size))
        caption.font = .systemFont(ofSize: 12, weight: .semibold)
        caption.textColor = NSColor(srgbRed: 152 / 255, green: 154 / 255, blue: 153 / 255, alpha: 1)
        caption.lineBreakMode = .byTruncatingTail
        caption.setAccessibilityElement(false)
        for view in [caption, tools, styles, history, viewport, outputs] { addSubview(view) }
        needsLayout = true
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let frames = ScreenshotEditorLayout(size: bounds.size)
        let height = caption.intrinsicContentSize.height
        caption.frame = frames.title.insetBy(dx: 0, dy: (frames.title.height - height) / 2)
        tools.frame = frames.toolbar
        styles.frame = frames.styles
        history.frame = frames.history
        viewport.frame = frames.canvas
        outputs.frame = frames.footer
    }
}
