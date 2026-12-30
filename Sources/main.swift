import AppKit

@MainActor
private final class FinepinAppDelegate: NSObject, NSApplicationDelegate {
    private let regionCapture = RegionCaptureController()
    private let pinMode = PinModeMenu()
    private lazy var settings = CaptureSettingsWindow(pinMenu: pinMode) { [weak self] kind, window in
        self?.regionCapture.capture(kind, from: window)
    }
    private var statusItem: NSStatusItem!
    private let menuConfiguration = MenuBarConfiguration.default

    func applicationDidFinishLaunching(_ notification: Notification) {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = String(localized: .init(menuConfiguration.appNameLocalizationKey))

        let menu = NSMenu()
        let captureItem = menu.addItem(withTitle: String(localized: "menu.captureRegion"),
                                       action: #selector(RegionCaptureController.captureRegion), keyEquivalent: "")
        captureItem.target = regionCapture
        menu.addItem(pinMode.item)
        menu.addItem(.separator())
        let settingsItem = menu.addItem(withTitle: String(localized: "menu.settings", table: "CaptureSettings"),
                                        action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: String(localized: .init(menuConfiguration.quitLocalizationKey)),
                               action: #selector(NSApplication.terminate(_:)),
                               keyEquivalent: menuConfiguration.quitKeyEquivalent)
        quit.target = application
        statusItem.menu = menu
    }

    @objc private func showSettings() {
        settings.show()
    }

    func applicationWillTerminate(_ notification: Notification) {
        regionCapture.cleanupForTermination()
    }
}

let application = NSApplication.shared
private let delegate = FinepinAppDelegate()
application.delegate = delegate
application.run()
