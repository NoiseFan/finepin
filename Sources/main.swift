import AppKit

let menuConfiguration = MenuBarConfiguration.default
let application = NSApplication.shared
let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
statusItem.button?.title = String(localized: .init(menuConfiguration.appNameLocalizationKey))

let menu = NSMenu()
let quit = menu.addItem(
    withTitle: String(localized: .init(menuConfiguration.quitLocalizationKey)),
    action: #selector(NSApplication.terminate(_:)),
    keyEquivalent: menuConfiguration.quitKeyEquivalent
)
quit.target = application
statusItem.menu = menu

application.run()
