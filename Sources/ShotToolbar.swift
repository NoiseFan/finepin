import AppKit

/// A presentational toolbar. The capture session owns the meaning of each action.
@MainActor
final class ShotToolbar: NSView {
    enum Contents: Equatable {
        case all(allowsScrolling: Bool)
        case regionActions, scrollActions
        case editorActions, pinEditor, pinOutputs
        case editorTools, editorHistory, editorExports
    }

    private enum RegionColor {
        static let normal = NSColor(srgbRed: 228 / 255, green: 232 / 255, blue: 238 / 255, alpha: 1)
        static let selected = NSColor(srgbRed: 0, green: 122 / 255, blue: 1, alpha: 1)
        static let disabled = NSColor(srgbRed: 139 / 255, green: 145 / 255, blue: 154 / 255, alpha: 1)
        static let cancel = NSColor(srgbRed: 1, green: 92 / 255, blue: 103 / 255, alpha: 1)
    }

    private let contents: Contents
    private let isRegion: Bool
    private var metrics: ShotToolbarLayout.Metrics { isRegion ? ShotToolbarLayout.region : ShotToolbarLayout.standard }
    private let performAction: (ShotToolbarAction) -> Void
    private var buttons: [ShotToolbarAction: NSButton] = [:]
    private var toolButtons: [ShotToolbarTool: NSButton] = [:]
    private var dividers: [NSView] = []
    private var buttonActions: [ObjectIdentifier: ShotToolbarAction] = [:]
    private(set) var state = ShotToolbarState()

    init(contents: Contents, regionScroll: Bool = false, perform: @escaping (ShotToolbarAction) -> Void) {
        self.contents = contents
        self.performAction = perform
        isRegion = contents == .regionActions
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 1
        if isRegion {
            layer?.backgroundColor = NSColor(srgbRed: 43 / 255, green: 47 / 255, blue: 53 / 255, alpha: 1).cgColor
            layer?.borderColor = NSColor(srgbRed: 80 / 255, green: 84 / 255, blue: 90 / 255, alpha: 1).cgColor
            layer?.cornerRadius = ShotToolbarLayout.toolbarHeight / 2
            layer?.masksToBounds = false
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.3
            layer?.shadowRadius = 10
            layer?.shadowOffset = CGSize(width: 0, height: -5)
        } else if contents == .editorTools || contents == .editorHistory || contents == .editorExports {
            layer?.borderWidth = 0
            if contents == .editorTools {
                layer?.backgroundColor = NSColor(srgbRed: 45 / 255, green: 48 / 255, blue: 46 / 255, alpha: 1).cgColor
                layer?.cornerRadius = 4
            }
        } else {
            layer?.backgroundColor = NSColor(srgbRed: 41 / 255, green: 45 / 255, blue: 52 / 255, alpha: 1).cgColor
            layer?.borderColor = NSColor.white.withAlphaComponent(0.13).cgColor
            layer?.cornerRadius = 12
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "toolbar.accessibility"))
        switch contents {
        case let .all(allowsScrolling):
            build(allowsScrolling: allowsScrolling)
        case .regionActions:
            addTool(.rectangle)
            addTool(.circle)
            addTool(.line)
            addTool(.arrow)
            addTool(.pen)
            addTool(.highlighter)
            addTool(.mosaic)
            addTool(.regionHighlight)
            addTool(.text)
            addTool(.number)
            addDivider()
            addHistoryButtons()
            addDivider()
            addCancelButton()
            addEditorButton()
            if regionScroll { addScrollButton() }
            addOutputButtons()
        case .scrollActions:
            addCancelButton()
            addEditorButton()
            addScrollButton()
            buttons[.scroll]?.contentTintColor = .controlAccentColor
            buttons[.scroll]?.setAccessibilityValue(String(localized: "toolbar.selected"))
            addButton(.output(.save), key: "scroll.save", table: "ScrollCapture",
                      icon: ShotIcons.load(output: .save), symbol: "folder")
            addCopyButton()
        case .editorTools:
            for tool in ScreenshotEditorLayout.tools { addTool(tool) }
        case .editorHistory:
            addHistoryButtons()
        case .editorExports:
            for (output, _) in ScreenshotEditorLayout.outputs {
                let title: String
                switch output {
                case .saveAs: title = String(localized: "editor.saveAs")
                case .save: title = String(localized: "editor.save")
                case .copy: title = String(localized: "toolbar.copy")
                case .editor: continue
                }
                let action = ShotToolbarAction.output(output)
                let button = ShotToolbarButton(title: title, target: self, action: #selector(buttonPressed(_:)))
                button.isBordered = false
                let ink = NSColor(srgbRed: 218 / 255, green: 219 / 255, blue: 217 / 255, alpha: 1)
                button.attributedTitle = NSAttributedString(string: title, attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: output == .copy ? NSColor.white : ink
                ])
                button.identifier = NSUserInterfaceItemIdentifier(action.identifier)
                button.setAccessibilityIdentifier(action.identifier)
                button.setAccessibilityLabel(title)
                addAction(action, to: button)
                buttons[action] = button
                addSubview(button)
            }
        case .editorActions, .pinEditor:
            addTool(.rectangle)
            addTool(.circle)
            addTool(.line)
            addTool(.arrow)
            addTool(.pen)
            addTool(.highlighter)
            addTool(.text)
            addTool(.mosaic)
            addTool(.regionHighlight)
            addTool(.number)
            addDivider()
            if case .pinEditor = contents {
                addButton(.pin, key: "pin.again", icon: ShotIcons.load(named: "Pin"), symbol: "pin.fill")
            }
            addHistoryButtons()
            if case .editorActions = contents {
                addDivider()
                addCancelButton()
                addOutputButtons()
            }
        case .pinOutputs:
            addOutputButtons()
        }
        if contents == .editorExports || contents == .editorHistory {
            for (action, button) in buttons {
                button.wantsLayer = true
                button.layer?.cornerRadius = 4
                let surface = action == .output(.copy)
                    ? NSColor(srgbRed: 0, green: 107 / 255, blue: 1, alpha: 1)
                    : NSColor(srgbRed: 42 / 255, green: 43 / 255, blue: 42 / 255, alpha: 1)
                button.layer?.backgroundColor = surface.cgColor
                (button.cell as? NSButtonCell)?.imageDimsWhenDisabled = false
            }
        }
        update(state: state)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    var preferredSize: CGSize {
        switch contents {
        case .editorTools: return CGSize(width: ScreenshotEditorLayout.toolsWidth, height: 32)
        case .editorHistory: return CGSize(width: ScreenshotEditorLayout.historyWidth, height: 32)
        case .editorExports: return CGSize(width: ScreenshotEditorLayout.outputWidth, height: 24)
        default: break
        }
        let count = toolButtons.count + buttons.count - (buttons[.scroll]?.isHidden == true ? 1 : 0)
        return metrics.size(buttonCount: count, dividerCount: dividers.count)
    }

    private var fitsEditorWidth = false

    /// Keep each button in its native coordinate system, as in Quick Actions.
    /// Let Auto Layout scale the whole row when the editor is narrower.
    func fitEditorWidth(in content: NSView) {
        fitsEditorWidth = true
        let native = preferredSize
        let preferred = widthAnchor.constraint(equalToConstant: native.width)
        // The toolbar must not force the content view past the window edges.
        preferred.priority = .defaultLow
        NSLayoutConstraint.activate([
            preferred,
            widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -16),
            heightAnchor.constraint(equalTo: widthAnchor, multiplier: native.height / native.width)
        ])
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if fitsEditorWidth && newSize.width > 0 && newSize.height > 0 { bounds.size = preferredSize }
    }

    func centerX(for tool: ShotToolbarTool) -> CGFloat? {
        layoutSubtreeIfNeeded()
        return toolButtons[tool]?.frame.midX
    }

    func setRegionScrollVisible(_ visible: Bool) {
        guard let button = buttons[.scroll], button.isHidden == visible else { return }
        button.isHidden = !visible
        needsLayout = true
    }

    func update(state: ShotToolbarState, scrollToolTip: String? = nil) {
        if let button = toolButtons[.number], state.nextStep != self.state.nextStep {
            button.image = state.nextStep == 1 ? ShotIcons.load(tool: .number) : Self.stepIcon(state.nextStep)
        }
        self.state = state
        for (tool, button) in toolButtons {
            let selected = tool == state.selectedTool
            if isRegion || contents == .editorTools {
                button.contentTintColor = selected ? RegionColor.selected : RegionColor.normal
            } else {
                button.contentTintColor = selected ? .controlAccentColor : .white.withAlphaComponent(0.9)
            }
            button.setAccessibilityValue(selected ? String(localized: "toolbar.selected") : nil)
        }
        buttons[.pin]?.isEnabled = state.canOutput
        buttons[.undo]?.isEnabled = state.canUndo
        buttons[.redo]?.isEnabled = state.canRedo
        if let scroll = buttons[.scroll] {
            scroll.isEnabled = state.canScroll
            let tip = scrollToolTip ?? String(localized: "toolbar.scroll")
            if scroll.toolTip != tip {
                scroll.toolTip = tip
                scroll.setAccessibilityHelp(scrollToolTip)
            }
        }
        for output in ShotToolbarOutput.allCases { buttons[.output(output)]?.isEnabled = state.canOutput }
        if contents == .editorExports || contents == .editorHistory {
            for button in buttons.values {
                button.alphaValue = button.isEnabled ? 1 : 0.45
            }
        }
        if isRegion {
            for (action, button) in buttons {
                let tint = action == .cancel ? RegionColor.cancel : RegionColor.normal
                button.contentTintColor = button.isEnabled ? tint : RegionColor.disabled
            }
        }
    }

    override func layout() {
        super.layout()
        switch contents {
        case .editorTools, .editorHistory:
            let stride: CGFloat = contents == .editorTools ? 34 : 36
            for (index, button) in subviews.enumerated() {
                button.frame = CGRect(x: CGFloat(index) * stride, y: 0, width: 32, height: 32)
            }
            return
        case .editorExports:
            var x: CGFloat = 0
            for (output, width) in ScreenshotEditorLayout.outputs {
                buttons[.output(output)]?.frame = CGRect(x: x, y: 0, width: width, height: 24)
                x += width + 8
            }
            return
        default: break
        }
        let metrics = self.metrics
        var x = metrics.inset
        for view in subviews where !view.isHidden {
            if view is NSButton {
                view.frame = CGRect(x: x, y: 4, width: ShotToolbarLayout.buttonSide, height: ShotToolbarLayout.buttonSide)
                x += ShotToolbarLayout.buttonSide
            } else {
                view.frame = CGRect(x: x + metrics.dividerPadding, y: bounds.midY - metrics.dividerHeight / 2,
                                    width: ShotToolbarLayout.dividerWidth, height: metrics.dividerHeight)
                x = view.frame.maxX + metrics.dividerPadding
            }
            x += metrics.gap
        }
    }

    private func build(allowsScrolling: Bool) {
        for tool in ShotToolbarTool.allCases {
            addTool(tool)
        }
        addDivider()
        addHistoryButtons()
        addDivider()
        addCancelButton()
        if allowsScrolling { addScrollButton() }
        addEditorButton()
        addOutputButtons()
    }

    private func addHistoryButtons() {
        addButton(.undo, key: "toolbar.undo", icon: ShotIcons.load(named: "Undo"), symbol: "arrow.uturn.backward")
        addButton(.redo, key: "toolbar.redo", icon: ShotIcons.load(named: "Redo"), symbol: "arrow.uturn.forward")
    }

    private func addEditorButton() {
        addButton(.output(.editor), key: "toolbar.editor", icon: ShotIcons.load(output: .editor), symbol: "macwindow")
    }

    private func addCancelButton() {
        addButton(.cancel, key: "toolbar.cancel", icon: ShotIcons.load(named: "Close"), symbol: "xmark")
    }

    private func addScrollButton() {
        addButton(.scroll, key: "toolbar.scroll", icon: ShotIcons.load(named: "ScrollingCapture"), symbol: "macwindow.badge.plus")
    }

    private func addOutputButtons() {
        addButton(.output(.save), key: "toolbar.save", icon: ShotIcons.load(output: .save), symbol: "folder")
        buttons[.output(.save)]?.toolTip = String(localized: "toolbar.save.desktop")
        addButton(.output(.saveAs), key: "toolbar.saveAs", icon: ShotIcons.load(output: .saveAs), symbol: "square.and.arrow.down")
        addCopyButton()
    }

    private func addCopyButton() {
        addButton(.output(.copy), key: "toolbar.copy", icon: ShotIcons.load(output: .copy), symbol: "doc.on.doc")
    }

    private static func stepIcon(_ number: Int) -> NSImage {
        let image = NSImage(size: CGSize(width: 24, height: 24), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let label = String(number) as NSString
            let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            let size = label.size(withAttributes: [.font: font])
            let scale = min(1, 17 / max(1, size.width))
            context.setFillColor(gray: 0, alpha: 1)
            context.fillEllipse(in: CGRect(x: 2, y: 2, width: 20, height: 20))
            context.setBlendMode(.destinationOut)
            context.translateBy(x: 12, y: 12)
            context.scaleBy(x: scale, y: scale)
            label.draw(at: CGPoint(x: -size.width / 2, y: -size.height / 2), withAttributes: [.font: font])
            return true
        }
        image.isTemplate = true
        return image
    }

    private func addTool(_ tool: ShotToolbarTool) {
        let button = makeButton(.tool(tool), title: String(localized: .init("toolbar.tool.\(tool.rawValue)")), icon: ShotIcons.load(tool: tool), symbol: tool.symbol)
        toolButtons[tool] = button
        addSubview(button)
    }

    private func addButton(_ action: ShotToolbarAction, key: String, table: String? = nil, icon: NSImage?, symbol: String) {
        let button = makeButton(action, title: String(localized: .init(key), table: table), icon: icon, symbol: symbol)
        buttons[action] = button
        addSubview(button)
    }

    private func makeButton(_ action: ShotToolbarAction, title: String, icon: NSImage?, symbol: String) -> NSButton {
        let image = icon
            ?? NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            ?? NSImage(size: NSSize(width: ShotToolbarLayout.iconSide, height: ShotToolbarLayout.iconSide))
        let button = ShotToolbarButton(image: image, target: self, action: #selector(buttonPressed(_:)))
        button.identifier = NSUserInterfaceItemIdentifier(action.identifier)
        button.toolTip = title
        button.imagePosition = NSControl.ImagePosition.imageOnly
        button.isBordered = false
        button.contentTintColor = NSColor.white.withAlphaComponent(0.9)
        if isRegion {
            // The disabled tint is already final. Do not halve its opacity again.
            (button.cell as? NSButtonCell)?.imageDimsWhenDisabled = false
        }
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.setAccessibilityIdentifier(action.identifier)
        button.setAccessibilityLabel(title)
        addAction(action, to: button)
        return button
    }

    private func addAction(_ action: ShotToolbarAction, to button: NSButton) {
        buttonActions[ObjectIdentifier(button)] = action
    }

    @objc private func buttonPressed(_ sender: NSButton) {
        guard let action = buttonActions[ObjectIdentifier(sender)] else { return }
        performAction(action)
    }

    private func addDivider() {
        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(isRegion ? 0.16 : 0.2).cgColor
        dividers.append(divider)
        addSubview(divider)
    }
}

private final class ShotToolbarButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private extension ShotToolbarTool {
    var symbol: String {
        switch self {
        case .rectangle: "rectangle"
        case .circle: "circle"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .pen: "pencil.tip"
        case .highlighter: "highlighter"
        case .mosaic: "square.grid.3x3"
        case .regionHighlight: "rectangle.dashed"
        case .text: "textformat"
        case .number: "1.circle"
        }
    }
}

private extension ShotToolbarAction {
    var identifier: String {
        switch self {
        case .tool(let tool): "tool.\(tool.rawValue)"
        case .pin: "pin.again"
        case .undo: "undo"
        case .redo: "redo"
        case .cancel: "cancel"
        case .scroll: "scroll"
        case .output(let output): "output.\(output.rawValue)"
        }
    }
}
