import AppKit

let application = NSApplication.shared
let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
statusItem.button?.title = String(localized: "app.name")

let menu = NSMenu()
let quit = menu.addItem(
    withTitle: String(localized: "menu.quit"),
    action: #selector(NSApplication.terminate(_:)),
    keyEquivalent: "q"
)
quit.target = application
statusItem.menu = menu

application.run()
