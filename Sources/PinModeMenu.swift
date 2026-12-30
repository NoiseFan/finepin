import AppKit

extension PinMode {
    var title: String {
        switch self {
        case .still: String(localized: "pin.mode.static")
        case .live: String(localized: "pin.mode.live")
        }
    }
}

@MainActor
final class PinModeMenu: NSObject {
    let item = NSMenuItem(title: String(localized: "pin.mode"), action: nil, keyEquivalent: "")
    private let preferences: PinPreferences
    var onChange: ((PinMode) -> Void)?

    init(preferences: PinPreferences = PinPreferences()) {
        self.preferences = preferences
        super.init()
        let menu = NSMenu(title: item.title)
        for mode in PinMode.allCases {
            let choice = menu.addItem(withTitle: mode.title, action: #selector(change(_:)), keyEquivalent: "")
            choice.target = self
            choice.representedObject = mode.rawValue
            if mode == .live { choice.toolTip = String(localized: "pin.live.help") }
        }
        item.submenu = menu
        refresh()
    }

    func refresh() {
        let mode = preferences.mode
        item.submenu?.items.forEach { $0.state = $0.representedObject as? String == mode.rawValue ? .on : .off }
        onChange?(mode)
    }

    func select(_ mode: PinMode) {
        preferences.mode = mode
        refresh()
    }

    @objc private func change(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = PinMode(rawValue: raw) else { return }
        select(mode)
    }
}
