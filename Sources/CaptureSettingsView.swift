import AppKit

@MainActor
final class CaptureSettingsView: NSView {
    private var styleRows: [StyleSettingRow] = []
    private let pinMenu: PinModeMenu
    private let scroll: ScrollPreferences
    private let destination: CaptureDestinationPreferences
    private let destinationButton = NSPopUpButton(frame: .zero, pullsDown: false)
    var onCapture: ((ManualCapture) -> Void)?
    private let pinButton = NSPopUpButton(frame: .zero, pullsDown: false)
    private let scrollButton = NSPopUpButton(frame: .zero, pullsDown: false)

    init(pinMenu: PinModeMenu, scroll: ScrollPreferences, styles: CaptureStylePreferences = CaptureStylePreferences(),
         destination: CaptureDestinationPreferences = CaptureDestinationPreferences()) {
        self.destination = destination
        self.pinMenu = pinMenu
        self.scroll = scroll
        let height = CGFloat(CaptureStylePreferences.Tool.allCases.count) * StyleSettingRow.height
        super.init(frame: NSRect(x: 0, y: 0, width: 474, height: 308 + height))

        let heading = NSTextField(labelWithString: String(localized: "settings.capture", table: "CaptureSettings"))
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        heading.frame = NSRect(x: 22, y: bounds.height - 40, width: 410, height: 20)
        addSubview(heading)

        let rows = addCard(y: bounds.height - 240, height: 192, title: heading.stringValue)
        for y: CGFloat in [48, 96, 144] { addDivider(to: rows, y: y) }
        for (index, kind) in ManualCapture.allCases.enumerated() {
            let title = String(localized: .init("settings.capture.\(kind.rawValue)"), table: "CaptureSettings")
            let button = NSButton(title: title, target: self, action: #selector(startCapture(_:)))
            button.bezelStyle = .rounded
            button.font = .systemFont(ofSize: 12)
            button.setAccessibilityIdentifier("settings.capture.\(kind.rawValue)")
            button.identifier = NSUserInterfaceItemIdentifier(kind.rawValue)
            let width: CGFloat = kind == .fullScreen ? 146 : 128
            button.frame = CGRect(x: 10 + CGFloat(index) * 134, y: 153, width: width, height: 30)
            rows.addSubview(button)
        }
        for mode in ManualCapture.Destination.allCases {
            let title = String(localized: .init("settings.destination.\(mode.rawValue)"), table: "CaptureSettings")
            destinationButton.addItem(withTitle: title)
            destinationButton.lastItem?.representedObject = mode.rawValue
        }
        destinationButton.setAccessibilityIdentifier("settings.capture.destination")

        let title = NSTextField(labelWithString: String(localized: "settings.styles", table: "CaptureSettings"))
        title.font = heading.font
        title.frame = NSRect(x: 22, y: height + 28, width: 410, height: 20)
        addSubview(title)
        let stylesCard = addCard(y: 20, height: height, title: title.stringValue)
        for tool in CaptureStylePreferences.Tool.allCases {
            let row = StyleSettingRow(tool: tool, preferences: styles, width: stylesCard.bounds.width)
            let y = CGFloat(styleRows.count + 1) * StyleSettingRow.height
            row.setFrameOrigin(CGPoint(x: 0, y: height - y))
            stylesCard.addSubview(row)
            if y < height { addDivider(to: stylesCard, y: height - y) }
            styleRows.append(row)
        }

        for mode in PinMode.allCases {
            pinButton.addItem(withTitle: mode.title)
            pinButton.lastItem?.representedObject = mode.rawValue
            if mode == .live { pinButton.lastItem?.toolTip = String(localized: "pin.live.help") }
        }
        for mode in ScrollMode.allCases {
            let title = switch mode {
            case .manual: String(localized: "settings.scroll.manual", table: "CaptureSettings")
            case .automatic: String(localized: "settings.scroll.automatic", table: "CaptureSettings")
            }
            scrollButton.addItem(withTitle: title)
            scrollButton.lastItem?.representedObject = mode.rawValue
        }
        addRow(String(localized: "settings.destination", table: "CaptureSettings"), in: rows, centerY: 120,
               button: destinationButton, action: #selector(changeDestination(_:)))
        addRow(pinMenu.item.title, in: rows, centerY: 72,
               button: pinButton, action: #selector(changePin(_:)))
        addRow(String(localized: "toolbar.scroll"), in: rows, centerY: 24,
               button: scrollButton, action: #selector(changeScroll(_:)))
        pinMenu.onChange = { [weak pinButton] mode in
            guard let pinButton else { return }
            pinButton.selectItem(at: pinButton.indexOfItem(withRepresentedObject: mode.rawValue))
        }
        reload()
    }

    required init?(coder: NSCoder) { nil }

    private func addCard(y: CGFloat, height: CGFloat, title: String) -> NSView {
        let card = NSBox(frame: NSRect(x: 20, y: y, width: bounds.width - 40, height: height))
        card.boxType = .custom
        card.titlePosition = .noTitle
        card.contentViewMargins = .zero
        card.cornerRadius = 10
        card.borderColor = .separatorColor
        card.fillColor = .controlBackgroundColor
        card.setAccessibilityLabel(title)
        addSubview(card)
        return card.contentView!
    }

    private func addDivider(to rows: NSView, y: CGFloat) {
        let divider = NSBox(frame: NSRect(x: 16, y: y, width: rows.bounds.width - 32, height: 1))
        divider.boxType = .separator
        rows.addSubview(divider)
    }

    private func addRow(_ title: String, in rows: NSView, centerY: CGFloat, button: NSPopUpButton, action: Selector) {
        let label = NSTextField(labelWithString: title)
        label.frame = NSRect(x: 14, y: centerY - 9, width: 172, height: 18)
        rows.addSubview(label)
        button.frame = NSRect(x: rows.bounds.width - 198, y: centerY - 14, width: 184, height: 28)
        button.setAccessibilityLabel(title)
        button.target = self
        button.action = action
        rows.addSubview(button)
    }

    func reload() {
        for row in styleRows { row.reload() }
        pinMenu.refresh()
        let index = destinationButton.indexOfItem(withRepresentedObject: destination.destination.rawValue)
        destinationButton.selectItem(at: index)
        scrollButton.selectItem(at: scrollButton.indexOfItem(withRepresentedObject: scroll.mode.rawValue))
    }

    @objc private func startCapture(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let kind = ManualCapture(rawValue: raw),
              window?.makeFirstResponder(nil) != false else { return }
        onCapture?(kind)
    }

    @objc private func changeDestination(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let mode = ManualCapture.Destination(rawValue: raw) else { return }
        destination.destination = mode
    }

    @objc private func changePin(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let mode = PinMode(rawValue: raw) else { return }
        pinMenu.select(mode)
    }

    @objc private func changeScroll(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let mode = ScrollMode(rawValue: raw) else { return }
        scroll.mode = mode
    }
}

@MainActor
private final class StyleSettingRow: NSView {
    static let height: CGFloat = 54
    private let tool: CaptureStylePreferences.Tool
    private let preferences: CaptureStylePreferences
    private let input: NumberInput
    private var palette: ShapeStyleControls?

    init(tool: CaptureStylePreferences.Tool, preferences: CaptureStylePreferences, width: CGFloat) {
        self.tool = tool
        self.preferences = preferences
        let title = String(localized: .init("toolbar.tool.\(tool.rawValue)"))
        let measurement = switch tool {
        case .text: String(localized: "toolbar.fontSize")
        case .mosaic: String(localized: "mosaic.size")
        default: String(localized: "shape.width")
        }
        let error = NSTextField(labelWithString: "")
        let name = tool == .text ? measurement : "\(title) · \(measurement)"
        input = NumberInput(value: preferences.width(tool), range: tool.range, label: name,
                            unit: tool.unit, errorLabel: error) { preferences.setWidth($0, for: tool) }
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: Self.height))
        let icon = NSImageView(frame: CGRect(x: 14, y: 24, width: 18, height: 18))
        if let type = ShotToolbarTool(rawValue: tool.rawValue) { icon.image = ShotIcons.load(tool: type) }
        icon.contentTintColor = .secondaryLabelColor
        addSubview(icon)
        let label = NSTextField(labelWithString: title)
        label.frame = CGRect(x: 39, y: 24, width: 100, height: 18)
        addSubview(label)

        if tool != .mosaic {
            let palette = ShapeStyleControls(settingsTool: tool.rawValue, label: title) { [weak self] index in
                self?.window?.makeFirstResponder(nil)
                preferences.setColor(index, for: tool)
                self?.reload()
            }
            palette.setFrameOrigin(CGPoint(x: width - 289, y: 18))
            self.palette = palette
            addSubview(palette)
        } else {
            let detail = NSTextField(labelWithString: measurement)
            detail.textColor = .secondaryLabelColor
            detail.frame = CGRect(x: width - 289, y: 24, width: 172, height: 18)
            addSubview(detail)
        }

        input.frame = CGRect(x: width - 98, y: 21, width: 60, height: 24)
        input.setAccessibilityIdentifier("settings.\(tool.rawValue).width")
        addSubview(input)
        let unit = NSTextField(labelWithString: tool.unit)
        unit.frame = CGRect(x: width - 34, y: 24, width: 22, height: 18)
        unit.textColor = .secondaryLabelColor
        addSubview(unit)
        error.frame = CGRect(x: 10, y: 2, width: width - 24, height: 15)
        error.alignment = .right
        error.textColor = .systemRed
        error.font = .systemFont(ofSize: 11)
        error.setAccessibilityIdentifier("settings.\(tool.rawValue).error")
        addSubview(error)
    }

    required init?(coder: NSCoder) { nil }

    func reload() {
        input.reload(preferences.width(tool))
        palette?.showSettingsColor(preferences.color(tool))
    }
}
