import AppKit

/// Actions exposed by the screenshot toolbar. The capture/session owner decides
/// what each action means, keeping this view independent from selection logic.
final class ShotToolbar: NSView {
    enum Tool: String, CaseIterable, Equatable, Hashable {
        case rectangle
        case circle
        case line
        case arrow
        case pen
        case highlighter
        case mosaic
        case regionHighlight
        case text
        case number
    }

    enum Output: String, CaseIterable, Equatable, Hashable {
        case editor
        case save
        case saveAs
        case copy
    }

    enum Action: Equatable, Hashable {
        case tool(Tool)
        case undo
        case redo
        case cancel
        case scroll
        case output(Output)
    }

    struct State: Equatable {
        var selectedTool: Tool?
        var canUndo: Bool
        var canRedo: Bool
        var canScroll: Bool
        var canOutput: Bool

        static let initial = State(selectedTool: nil, canUndo: false, canRedo: false,
                                   canScroll: false, canOutput: false)
    }

    static let buttonSide: CGFloat = 36
    static let iconSide: CGFloat = 24
    static let horizontalInset: CGFloat = 10
    static let interButtonSpacing: CGFloat = 4
    static let dividerWidth: CGFloat = 1
    static let dividerInset: CGFloat = 10
    static let toolbarHeight: CGFloat = 44
    static let surface = NSColor(srgbRed: 41 / 255, green: 45 / 255, blue: 52 / 255, alpha: 1)
    static let edge = NSColor.white.withAlphaComponent(0.13)
    static let ink = NSColor(srgbRed: 228 / 255, green: 232 / 255, blue: 238 / 255, alpha: 1)
    static let accent = NSColor.controlAccentColor
    static let cancelInk = NSColor(srgbRed: 1, green: 92 / 255, blue: 103 / 255, alpha: 1)

    private let performAction: (Action) -> Void
    private var buttons: [Action: ShotToolbarButton] = [:]
    private var toolButtons: [Tool: ShotToolbarButton] = [:]
    private var dividerViews: [NSView] = []
    private(set) var state = State.initial

    init(allowsScrolling: Bool = true, perform: @escaping (Action) -> Void) {
        self.performAction = perform
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Self.surface.cgColor
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        layer?.borderColor = Self.edge.cgColor
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.32
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -3)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "toolbar.accessibility"))
        buildButtons(allowsScrolling: allowsScrolling)
        update(state: .initial)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    var preferredSize: CGSize {
        ShotToolbarLayout.size(buttonCount: buttons.count, dividerCount: dividerViews.count)
    }

    func update(state newState: State) {
        state = newState
        for (tool, button) in toolButtons {
            let selected = tool == newState.selectedTool
            button.isSelected = selected
            button.contentTintColor = selected ? Self.accent : Self.ink
            button.setAccessibilityValue(selected ? String(localized: "toolbar.selected") : nil)
        }
        buttons[.undo]?.isEnabled = newState.canUndo
        buttons[.redo]?.isEnabled = newState.canRedo
        buttons[.scroll]?.isEnabled = newState.canScroll
        for output in Output.allCases {
            buttons[.output(output)]?.isEnabled = newState.canOutput
        }
    }

    override func layout() {
        super.layout()
        var x = Self.horizontalInset
        for (index, subview) in subviews.enumerated() {
            if subview is ShotToolbarButton {
                subview.frame = CGRect(x: x, y: 4, width: Self.buttonSide, height: Self.buttonSide)
                x += Self.buttonSide
            } else {
                subview.frame = CGRect(x: x, y: Self.dividerInset, width: Self.dividerWidth,
                                       height: Self.toolbarHeight - 2 * Self.dividerInset)
                x += Self.dividerWidth
            }
            if index < subviews.count - 1 { x += Self.interButtonSpacing }
        }
    }

    private func buildButtons(allowsScrolling: Bool) {
        for tool in Tool.allCases {
            let title = String(localized: "toolbar.tool.\(tool.rawValue)")
            let button = makeButton(action: .tool(tool), title: title,
                                    icon: ShotIcons.tools[tool] ?? nil,
                                    fallbackSymbol: tool.fallbackSymbol)
            toolButtons[tool] = button
            addSubview(button)
        }
        addDivider()
        addButton(.undo, title: String(localized: "toolbar.undo"), icon: ShotIcons.undo,
                  fallbackSymbol: "arrow.uturn.backward")
        addButton(.redo, title: String(localized: "toolbar.redo"), icon: ShotIcons.redo,
                  fallbackSymbol: "arrow.uturn.forward")
        addDivider()
        addButton(.cancel, title: String(localized: "toolbar.cancel"), icon: ShotIcons.close,
                  fallbackSymbol: "xmark", tint: Self.cancelInk)
        if allowsScrolling {
            addButton(.scroll, title: String(localized: "toolbar.scroll"), icon: ShotIcons.load("ScrollingCapture"),
                      fallbackSymbol: "macwindow.badge.plus")
        }
        addButton(.output(.editor), title: String(localized: "toolbar.editor"), icon: ShotIcons.outputs[.editor] ?? nil,
                  fallbackSymbol: "macwindow")
        addButton(.output(.save), title: String(localized: "toolbar.save"), icon: ShotIcons.outputs[.save] ?? nil,
                  fallbackSymbol: "folder")
        addButton(.output(.saveAs), title: String(localized: "toolbar.saveAs"), icon: ShotIcons.outputs[.saveAs] ?? nil,
                  fallbackSymbol: "square.and.arrow.down")
        addButton(.output(.copy), title: String(localized: "toolbar.copy"), icon: ShotIcons.outputs[.copy] ?? nil,
                  fallbackSymbol: "doc.on.doc")
    }

    private func addButton(_ action: Action, title: String, icon: NSImage?, fallbackSymbol: String,
                           tint: NSColor = ShotToolbar.ink) {
        let button = makeButton(action: action, title: title, icon: icon, fallbackSymbol: fallbackSymbol, tint: tint)
        buttons[action] = button
        addSubview(button)
    }

    private func makeButton(action: Action, title: String, icon: NSImage?, fallbackSymbol: String,
                            tint: NSColor = ShotToolbar.ink) -> ShotToolbarButton {
        let button = ShotToolbarButton(title: title, icon: icon, fallbackSymbol: fallbackSymbol, tint: tint) { [weak self] in
            self?.performAction(action)
        }
        return button
    }

    private func addDivider() {
        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.2).cgColor
        dividerViews.append(divider)
        addSubview(divider)
    }
}

private extension ShotToolbar.Tool {
    var fallbackSymbol: String {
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

private final class ShotToolbarButton: NSButton {
    private let invoke: () -> Void
    var isSelected = false

    init(title: String, icon: NSImage?, fallbackSymbol: String, tint: NSColor, invoke: @escaping () -> Void) {
        self.invoke = invoke
        super.init(frame: .zero)
        imagePosition = .imageOnly
        isBordered = false
        focusRingType = .exterior
        toolTip = title
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        contentTintColor = tint
        if let icon {
            setTemplateImage(icon, side: ShotToolbar.iconSide)
        } else {
            image = NSImage(systemSymbolName: fallbackSymbol, accessibilityDescription: title)?
                .withSymbolConfiguration(.init(pointSize: 17, weight: .medium))
        }
        target = self
        action = #selector(activate)
    }

    required init?(coder: NSCoder) { nil }

    func setTemplateImage(_ source: NSImage, side: CGFloat) {
        let image = source.copy() as! NSImage
        image.isTemplate = true
        image.size = CGSize(width: side, height: side)
        self.image = image
        imageScaling = .scaleNone
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: isEnabled ? .pointingHand : .arrow)
    }

    @objc private func activate() { invoke() }
}

@MainActor
enum ShotToolbarLayout {
    static func size(buttonCount: Int, dividerCount: Int) -> CGSize {
        let itemCount = max(0, buttonCount) + max(0, dividerCount)
        let gapCount = max(0, itemCount - 1)
        let contentWidth = CGFloat(max(0, buttonCount)) * ShotToolbar.buttonSide
            + CGFloat(gapCount) * ShotToolbar.interButtonSpacing
            + CGFloat(max(0, dividerCount)) * ShotToolbar.dividerWidth
        return CGSize(width: 2 * ShotToolbar.horizontalInset + contentWidth, height: ShotToolbar.toolbarHeight)
    }


}
