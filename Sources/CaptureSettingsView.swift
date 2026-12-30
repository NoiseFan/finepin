import AppKit

@MainActor
final class CaptureSettingsView: NSView {
    private let pinMenu: PinModeMenu
    private let scroll: ScrollPreferences
    private let pinButton = NSPopUpButton(frame: .zero, pullsDown: false)
    private let scrollButton = NSPopUpButton(frame: .zero, pullsDown: false)

    init(pinMenu: PinModeMenu, scroll: ScrollPreferences) {
        self.pinMenu = pinMenu
        self.scroll = scroll
        super.init(frame: NSRect(x: 0, y: 0, width: 440, height: 164))

        let heading = NSTextField(labelWithString: String(localized: "settings.capture", table: "CaptureSettings"))
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        heading.frame = NSRect(x: 22, y: 124, width: 396, height: 20)
        addSubview(heading)

        let card = NSBox(frame: NSRect(x: 20, y: 20, width: 400, height: 96))
        card.boxType = .custom
        card.titlePosition = .noTitle
        card.contentViewMargins = .zero
        card.cornerRadius = 10
        card.borderColor = .separatorColor
        card.fillColor = .controlBackgroundColor
        card.setAccessibilityLabel(heading.stringValue)
        addSubview(card)
        let rows = card.contentView!
        let divider = NSBox(frame: NSRect(x: 16, y: rows.bounds.midY, width: rows.bounds.width - 32, height: 1))
        divider.boxType = .separator
        rows.addSubview(divider)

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
        addRow(pinMenu.item.title, in: rows, centerY: rows.bounds.height * 0.75,
               button: pinButton, action: #selector(changePin(_:)))
        addRow(String(localized: "toolbar.scroll"), in: rows, centerY: rows.bounds.height * 0.25,
               button: scrollButton, action: #selector(changeScroll(_:)))
        pinMenu.onChange = { [weak pinButton] mode in
            guard let pinButton else { return }
            pinButton.selectItem(at: pinButton.indexOfItem(withRepresentedObject: mode.rawValue))
        }
        reload()
    }

    required init?(coder: NSCoder) { nil }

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
        pinMenu.refresh()
        scrollButton.selectItem(at: scrollButton.indexOfItem(withRepresentedObject: scroll.mode.rawValue))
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
