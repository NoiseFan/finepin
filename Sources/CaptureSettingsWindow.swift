import AppKit

@MainActor
final class CaptureSettingsWindow {
    private let window: NSWindow
    private let settings: CaptureSettingsView

    init(pinMenu: PinModeMenu, defaults: UserDefaults = .standard,
         onCapture: @escaping (ManualCapture, NSWindow) -> Void = { _, _ in }) {
        settings = CaptureSettingsView(pinMenu: pinMenu, scroll: ScrollPreferences(defaults),
                                       styles: CaptureStylePreferences(defaults), destination: CaptureDestinationPreferences(defaults))
        window = NSWindow(contentRect: settings.bounds, styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = String(localized: "settings.title", table: "CaptureSettings")
        window.isReleasedWhenClosed = false
        window.contentView = settings
        window.center()
        settings.onCapture = { [weak window] kind in
            guard let window else { return }
            onCapture(kind, window)
        }
    }

    func show() {
        settings.reload()
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
}
