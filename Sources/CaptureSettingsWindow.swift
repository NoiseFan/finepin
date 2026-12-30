import AppKit

@MainActor
final class CaptureSettingsWindow {
    private let window: NSWindow
    private let settings: CaptureSettingsView
    private let documentSize: CGSize

    init(pinMenu: PinModeMenu, defaults: UserDefaults = .standard,
         onCapture: @escaping (ManualCapture, NSWindow) -> Void = { _, _ in }) {
        settings = CaptureSettingsView(pinMenu: pinMenu, scroll: ScrollPreferences(defaults),
                                       styles: CaptureStylePreferences(defaults), destination: CaptureDestinationPreferences(defaults))
        documentSize = settings.bounds.size
        window = NSWindow(contentRect: settings.bounds, styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = String(localized: "settings.title", table: "CaptureSettings")
        window.isReleasedWhenClosed = false
        fitContent(to: window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame)
        window.center()
        settings.onCapture = { [weak window] kind in
            guard let window else { return }
            onCapture(kind, window)
        }
    }

    private func fitContent(to visibleFrame: CGRect?) {
        let full = documentSize
        let available = visibleFrame.map { window.contentRect(forFrameRect: $0).size } ?? full
        if full.width <= available.width && full.height <= available.height {
            if window.contentView !== settings {
                settings.removeFromSuperview()
                window.setContentSize(full)
                window.contentView = settings
            }
            return
        }

        // Keep the document at its natural size. A legacy scrollbar reserves
        // space, whereas an overlay scrollbar fits inside the outer padding.
        let scroll = window.contentView as? NSScrollView ?? NSScrollView()
        let gutter = scroll.scrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let width = full.width + (available.height < full.height ? gutter : 0)
        let height = full.height + (available.width < width ? gutter : 0)
        scroll.hasVerticalScroller = available.height < height
        scroll.hasHorizontalScroller = available.width < width
        scroll.drawsBackground = false
        if window.contentView !== scroll {
            window.contentView = scroll
            settings.setFrameSize(full)
            scroll.documentView = settings
        }
        let size = CGSize(width: min(width, available.width), height: min(height, available.height))
        window.setContentSize(size)
        scroll.layoutSubtreeIfNeeded()
        settings.scrollToVisible(CGRect(x: 0, y: full.height - 1, width: 1, height: 1))
    }

    func show() {
        if !window.isVisible { fitContent(to: window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame) }
        settings.reload()
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
}
