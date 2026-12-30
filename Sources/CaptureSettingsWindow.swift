import AppKit

@MainActor
final class CaptureSettingsWindow {
    private let window: NSWindow
    private let settings: CaptureSettingsView

    init(pinMenu: PinModeMenu) {
        settings = CaptureSettingsView(pinMenu: pinMenu, scroll: ScrollPreferences())
        window = NSWindow(contentRect: settings.bounds, styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = String(localized: "settings.title", table: "CaptureSettings")
        window.isReleasedWhenClosed = false
        window.contentView = settings
        window.center()
    }

    func show() {
        settings.reload()
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
}
