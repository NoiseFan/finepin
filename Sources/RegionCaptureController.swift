import AppKit
import CoreGraphics
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor
final class RegionCaptureController: NSObject {
    private var panels: [SelectionOverlayPanel] = []
    private var snapshots: [CGDirectDisplayID: CGImage] = [:]
    private var displaySnapshots: [CGDirectDisplayID: DisplaySnapshot] = [:]
    private var lastSelectionStore = LastSelectionStore()
    private var selectedDisplay: CGDirectDisplayID?
    private var selectedRect: CGRect?
    private var savePanel: NSSavePanel?
    private var pendingCaptureURL: URL?
    private var pendingOutput: LastSelection?
    private var originApplication: NSRunningApplication?
    private var sessionActive = false
    private var sessionToken = UUID()
    private var snapshotTask: Task<Void, Never>?

    @objc func captureRegion() {
        guard !sessionActive else { return }
        guard hasScreenRecordingAccess() else { return }
        sessionActive = true
        sessionToken = UUID()
        beginSession()
    }

    private func hasScreenRecordingAccess() -> Bool {
        guard CGPreflightScreenCaptureAccess() else {
            let alert = NSAlert()
            alert.messageText = String(localized: "capture.permission.title")
            alert.informativeText = String(localized: "capture.permission.message")
            alert.addButton(withTitle: String(localized: "capture.permission.openSettings"))
            alert.addButton(withTitle: String(localized: "capture.permission.cancel"))
            if alert.runModal() == .alertFirstButtonReturn,
               let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(settingsURL)
            }
            return false
        }
        return true
    }

    private func beginSession() {
        originApplication = NSWorkspace.shared.frontmostApplication
        let token = sessionToken
        snapshotTask = Task { @MainActor [weak self] in await self?.captureSnapshots(token: token) }
    }

    private func captureSnapshots(token: UUID) async {
        guard isCurrentSession(token) else { return }
        let screens = NSScreen.screens
        let captured: [(NSScreen, CGDirectDisplayID, CGImage)]
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            var result: [(NSScreen, CGDirectDisplayID, CGImage)] = []
            for screen in screens {
                guard isCurrentSession(token) else { return }
                guard let displayID = displayID(for: screen),
                      let display = content.displays.first(where: { $0.displayID == displayID }) else {
                    cancelSession()
                    return
                }
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let configuration = SCStreamConfiguration()
                configuration.width = display.width
                configuration.height = display.height
                configuration.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                guard isCurrentSession(token) else { return }
                result.append((screen, displayID, image))
            }
            captured = result
        } catch {
            NSLog("Finepin: failed to capture display snapshots: \(error)")
            if isCurrentSession(token) { cancelSession() }
            return
        }

        guard isCurrentSession(token), !captured.isEmpty else {
            if isCurrentSession(token) { cancelSession() }
            return
        }

        snapshots = Dictionary(uniqueKeysWithValues: captured.map { ($0.1, $0.2) })
        displaySnapshots = Dictionary(uniqueKeysWithValues: captured.map {
            ($0.1, DisplaySnapshot(identifier: "display-\($0.1)",
                                   pixelWidth: $0.2.width,
                                   pixelHeight: $0.2.height,
                                   scale: Double($0.0.backingScaleFactor)))
        })
        panels = captured.map { screen, displayID, image in
            let panel = SelectionOverlayPanel(frame: screen.frame)
            let view = SelectionOverlayView(image: image,
                                            displayID: displayID,
                                            onDrag: { [weak self, weak panel] rect in
                                                self?.updateSelection(rect, on: panel)
                                            },
                                            onClick: { [weak self, weak panel] point in
                                                self?.handleClick(at: point, on: panel)
                                            },
                                            onFullScreen: { [weak self] event in self?.selectFullScreenAtMouse(event) },
                                            onRestore: { [weak self] event in self?.restoreSelectionAtMouse(event) },
                                            onCancel: { [weak self] in self?.cancelSession() },
                                            onConfirm: { [weak self, weak panel] in
                                                self?.confirmSelection(on: panel)
                                            })
            panel.contentView = view
            panel.makeKeyAndOrderFront(nil)
            return panel
        }
        panels.forEach { $0.orderFrontRegardless() }
    }

    private func isCurrentSession(_ token: UUID) -> Bool {
        sessionActive && token == sessionToken
    }

    private func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return screen.deviceDescription[key] as? CGDirectDisplayID
    }

    private func updateSelection(_ rect: CGRect, on panel: SelectionOverlayPanel?) {
        guard let panel, let view = panel.contentView as? SelectionOverlayView else { return }
        let nextRect = rect.standardized.intersection(view.bounds)
        guard nextRect.width > 0, nextRect.height > 0 else {
            clearSelection()
            return
        }
        selectedDisplay = view.displayID
        if selectedRect != nextRect {
            if let pendingCaptureURL {
                try? FileManager.default.removeItem(at: pendingCaptureURL)
                self.pendingCaptureURL = nil
            }
            pendingOutput = nil
            selectedRect = nextRect
        }
        panels.forEach {
            guard let otherView = $0.contentView as? SelectionOverlayView else { return }
            otherView.showsWaitingHint = false
            if $0 !== panel { otherView.selection = nil }
        }
        view.selection = selectedRect
        panel.orderFrontRegardless()
    }

    private func clearSelection() {
        if let pendingCaptureURL {
            try? FileManager.default.removeItem(at: pendingCaptureURL)
            self.pendingCaptureURL = nil
        }
        pendingOutput = nil
        selectedDisplay = nil
        selectedRect = nil
        panels.forEach {
            guard let view = $0.contentView as? SelectionOverlayView else { return }
            view.selection = nil
            view.showsWaitingHint = true
        }
    }

    private func handleClick(at point: CGPoint, on panel: SelectionOverlayPanel?) {
        guard let panel, isExposedDesktopPoint(point, below: panel) else { return }
        selectFullScreen(on: panel)
    }

    private func isExposedDesktopPoint(_ point: CGPoint, below panel: SelectionOverlayPanel) -> Bool {
        let screenPoint = panel.convertToScreen(NSRect(origin: point, size: .zero)).origin
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenBelowWindow,
                                                 CGWindowID(panel.windowNumber)) as? [[String: Any]] ?? []
        for window in windows {
            let ownerPID = window[kCGWindowOwnerPID as String] as? pid_t
            guard ownerPID != ProcessInfo.processInfo.processIdentifier,
                  let layer = window[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let alpha = window[kCGWindowAlpha as String] as? CGFloat,
                  alpha > 0,
                  let boundsDictionary = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary) else { continue }
            let ownerName = window[kCGWindowOwnerName as String] as? String ?? ""
            let windowName = window[kCGWindowName as String] as? String ?? ""
            if ownerName == "Finder", windowName.isEmpty || windowName == "Desktop" { continue }
            if bounds.contains(screenPoint) { return false }
        }
        return true
    }

    private func selectFullScreen(on panel: SelectionOverlayPanel?) {
        guard let panel, let view = panel.contentView as? SelectionOverlayView else { return }
        updateSelection(view.bounds, on: panel)
    }

    private func selectFullScreenAtMouse(_ event: NSEvent) {
        guard NSEvent.pressedMouseButtons == 0, selectedRect == nil else { return }
        let mouseLocation = NSEvent.mouseLocation
        guard let panel = panels.first(where: { $0.frame.contains(mouseLocation) }) else { return }
        guard let view = panel.contentView as? SelectionOverlayView,
              panel.firstResponder === view else { return }
        selectFullScreen(on: panel)
    }

    private func restoreSelectionAtMouse(_ event: NSEvent) {
        guard NSEvent.pressedMouseButtons == 0, selectedRect == nil else { return }
        let mouseLocation = NSEvent.mouseLocation
        guard let panel = panels.first(where: { $0.frame.contains(mouseLocation) }),
              let view = panel.contentView as? SelectionOverlayView,
              panel.firstResponder === view,
              let display = displaySnapshots[view.displayID],
              let candidate = lastSelectionStore.restoreCandidate(for: display) else { return }
        let scaleX = view.bounds.width / CGFloat(display.pixelWidth)
        let scaleY = view.bounds.height / CGFloat(display.pixelHeight)
        let restoredRect = CGRect(x: CGFloat(candidate.x) * scaleX,
                                  y: view.bounds.height - CGFloat(candidate.y + candidate.height) * scaleY,
                                  width: CGFloat(candidate.width) * scaleX,
                                  height: CGFloat(candidate.height) * scaleY)
        updateSelection(restoredRect, on: panel)
    }

    private func confirmSelection(on panel: SelectionOverlayPanel?) {
        guard let panel,
              let view = panel.contentView as? SelectionOverlayView,
              let selection = selectedRect,
              selection.width > 0,
              selection.height > 0,
              selectedDisplay == view.displayID else { return }
        view.selection = selection
        presentSavePanel(for: view.image, selection: selection, in: view.bounds)
    }

    private func presentSavePanel(for image: CGImage, selection: CGRect, in bounds: CGRect) {
        guard savePanel == nil else { return }
        if pendingCaptureURL == nil {
            pendingCaptureURL = writeTemporaryPNG(image: image, selection: selection, in: bounds)
            pendingOutput = makeLastSelection(selection: selection, in: bounds)
        }
        guard let captureURL = pendingCaptureURL else {
            presentSaveFailureAlert()
            return
        }
        let panel = NSSavePanel()
        savePanel = panel
        panel.title = String(localized: "capture.save.title")
        panel.nameFieldStringValue = defaultFilename()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.begin { [weak self] response in
            Task { @MainActor in
                guard let self else {
                    try? FileManager.default.removeItem(at: captureURL)
                    return
                }
                self.savePanel = nil
                guard response == .OK, let destinationURL = panel.url else {
                    return
                }
                self.saveCapture(from: captureURL, to: destinationURL)
            }
        }
    }

    private func makeLastSelection(selection: CGRect, in bounds: CGRect) -> LastSelection? {
        guard let selectedDisplay,
              let display = displaySnapshots[selectedDisplay],
              let pixels = pixelRect(for: selection, in: bounds) else { return nil }
        return LastSelection(display: display,
                             rect: SelectionRect(x: pixels.minX,
                                                 y: pixels.minY,
                                                 width: pixels.width,
                                                 height: pixels.height))
    }

    private func pixelRect(for selection: CGRect, in bounds: CGRect) -> CGRect? {
        guard let selectedDisplay,
              let image = snapshots[selectedDisplay] else { return nil }
        let scaleX = CGFloat(image.width) / max(bounds.width, 1)
        let scaleY = CGFloat(image.height) / max(bounds.height, 1)
        let pixelRect = CGRect(x: selection.minX * scaleX,
                               y: CGFloat(image.height) - selection.maxY * scaleY,
                               width: selection.width * scaleX,
                               height: selection.height * scaleY)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            .integral
        return pixelRect.width > 0 && pixelRect.height > 0 ? pixelRect : nil
    }

    private func writeTemporaryPNG(image: CGImage, selection: CGRect, in bounds: CGRect) -> URL? {
        guard let pixelRect = pixelRect(for: selection, in: bounds),
              let cropped = image.cropping(to: pixelRect) else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Finepin-\(UUID().uuidString)")
            .appendingPathExtension("png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cropped, nil)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return url
    }

    private func saveCapture(from captureURL: URL, to destinationURL: URL) {
        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: captureURL)
            } else {
                try FileManager.default.moveItem(at: captureURL, to: destinationURL)
            }
            pendingCaptureURL = nil
            if let pendingOutput {
                lastSelectionStore.commitSuccessfulOutput(pendingOutput)
            }
            self.pendingOutput = nil
            endSession()
        } catch {
            presentSaveFailureAlert()
            NSLog("Finepin: failed to save region capture: \(error)")
        }
    }

    private func presentSaveFailureAlert() {
        let alert = NSAlert()
        alert.messageText = String(localized: "capture.save.failure.title")
        alert.informativeText = String(localized: "capture.save.failure.message")
        alert.addButton(withTitle: String(localized: "capture.save.failure.retry"))
        if alert.runModal() == .alertFirstButtonReturn {
            retrySavePanel()
        }
    }

    private func retrySavePanel() {
        guard let selectedDisplay,
              let panel = panels.first(where: { ($0.contentView as? SelectionOverlayView)?.displayID == selectedDisplay }),
              let view = panel.contentView as? SelectionOverlayView,
              let selection = selectedRect else { return }
        presentSavePanel(for: view.image, selection: selection, in: view.bounds)
    }

    private func cancelSession() {
        savePanel?.orderOut(nil)
        savePanel = nil
        endSession()
    }

    private func endSession() {
        snapshotTask?.cancel()
        snapshotTask = nil
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        snapshots.removeAll()
        displaySnapshots.removeAll()
        if let pendingCaptureURL {
            try? FileManager.default.removeItem(at: pendingCaptureURL)
            self.pendingCaptureURL = nil
        }
        pendingOutput = nil
        selectedDisplay = nil
        selectedRect = nil
        sessionActive = false
        sessionToken = UUID()
        let application = originApplication
        originApplication = nil
        application?.activate()
    }

    func cleanupForTermination() {
        snapshotTask?.cancel()
        snapshotTask = nil
        savePanel?.orderOut(nil)
        savePanel = nil
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        snapshots.removeAll()
        displaySnapshots.removeAll()
        if let pendingCaptureURL {
            try? FileManager.default.removeItem(at: pendingCaptureURL)
            self.pendingCaptureURL = nil
        }
        pendingOutput = nil
        selectedDisplay = nil
        selectedRect = nil
        sessionActive = false
        sessionToken = UUID()
        originApplication = nil
    }

    private func defaultFilename() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "Finepin-\(formatter.string(from: Date())).png"
    }
}
