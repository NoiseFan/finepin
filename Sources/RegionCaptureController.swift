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
    private var pendingWindowCaptureImage: CGImage?
    private var pendingWindowCaptureURL: URL?
    private var windowEntries: [FinepinWindowTargets.Entry] = []
    private var windowSelectionController: FinepinWindowSelectionController?
    private var originApplication: NSRunningApplication?
    private var sessionActive = false
    private var sessionToken = UUID()
    private var snapshotTask: Task<Void, Never>?
    private var windowCaptureTask: Task<Void, Never>?
    private var captureSession = RegionCaptureSession()
    private var pendingEditorURL: URL?
    private var editorCleanupTasks: [URL: Task<Void, Never>] = [:]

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
        makeWindowSelectionController()
        if let firstDisplay = captured.first.flatMap({ displaySnapshots[$0.1] }) {
            captureSession.begin(display: firstDisplay)
        }
        panels = captured.map { screen, displayID, image in
            let panel = SelectionOverlayPanel(frame: screen.frame)
            let view = SelectionOverlayView(image: image,
                                            displayID: displayID,
                                            onPointerDown: { [weak self, weak panel] point, shiftHeld in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.beginWindowPointer(at: point, on: panel, shiftHeld: shiftHeld)
                                            },
                                            onPointerMove: { [weak self, weak panel] point in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.moveWindowPointer(to: point, on: panel)
                                            },
                                            onPointerUp: { [weak self, weak panel] point, shiftHeld in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.endWindowPointer(at: point, on: panel, shiftHeld: shiftHeld)
                                            },
                                            onShiftChanged: { [weak self] held in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.windowShiftChanged(held)
                                            },
                                            onZoomIn: { [weak self, weak panel] in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.changeMagnifierZoom(on: panel, increasing: true)
                                            },
                                            onZoomOut: { [weak self, weak panel] in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.changeMagnifierZoom(on: panel, increasing: false)
                                            },
                                            onCopyColor: { [weak self, weak panel] in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.copyMagnifierColor(on: panel)
                                            },
                                            onCopyCapture: { [weak self, weak panel] in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.copyCapture(on: panel)
                                            },
                                            onSaveCapture: { [weak self, weak panel] in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.confirmSelection(on: panel)
                                            },
                                            onOpenEditor: { [weak self, weak panel] in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.openEditor(on: panel)
                                            },
                                            onFullScreen: { [weak self] event in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.selectFullScreenAtMouse(event)
                                            },
                                            onRestore: { [weak self] event in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.restoreSelectionAtMouse(event)
                                            },
                                            onCancel: { [weak self] in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.cancelSession()
                                            })
            panel.contentView = view
            view.windowSelectionMode = windowSelectionController != nil
            panel.makeKeyAndOrderFront(nil)
            return panel
        }
        panels.forEach { $0.orderFrontRegardless() }
        let pointer = NSEvent.mouseLocation
        if let panel = panels.first(where: { $0.frame.contains(pointer) }) {
            moveWindowPointer(to: panel.convertPoint(fromScreen: pointer), on: panel)
        }
    }

    private func isCurrentSession(_ token: UUID) -> Bool {
        sessionActive && token == sessionToken
    }

    private func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return screen.deviceDescription[key] as? CGDirectDisplayID
    }

    private func displayCoordinateSpaces() -> [FinepinWindowCoordinates.DisplaySpace] {
        NSScreen.screens.compactMap { screen in
            guard let id = displayID(for: screen) else { return nil }
            return FinepinWindowCoordinates.DisplaySpace(quartzBounds: CGDisplayBounds(id),
                                                         appKitFrame: screen.frame)
        }
    }

    private func appKitBounds(fromQuartzBounds bounds: CGRect,
                              spaces: [FinepinWindowCoordinates.DisplaySpace]) -> CGRect {
        let converted = FinepinWindowCoordinates.appKitBounds(fromQuartzBounds: bounds,
                                                               spaces: spaces)
        if !converted.isNull, !converted.isEmpty { return converted }
        let primaryDisplayMaxY = NSScreen.main?.frame.maxY
            ?? NSScreen.screens.map(\.frame.maxY).max()
            ?? 0
        return FinepinWindowCoordinates.appKitBounds(fromQuartzBounds: bounds,
                                                     primaryDisplayMaxY: primaryDisplayMaxY)
    }

    private var acceptsSelectionInput: Bool {
        windowCaptureTask == nil && pendingWindowCaptureImage == nil && savePanel == nil
    }

    private func updateSelection(_ rect: CGRect, on panel: SelectionOverlayPanel?, isFinal: Bool = true) {
        guard acceptsSelectionInput, let panel, let view = panel.contentView as? SelectionOverlayView else { return }
        let nextRect = rect.standardized.intersection(view.bounds)
        guard nextRect.width > 0, nextRect.height > 0 else {
            if case .saving = captureSession.phase { return }
            clearSelection()
            return
        }
        let previousDisplay = selectedDisplay
        selectedDisplay = view.displayID
        guard let lastSelection = makeLastSelection(selection: nextRect, in: view.bounds),
              captureSession.select(lastSelection) else {
            selectedDisplay = previousDisplay
            return
        }
        if selectedRect != nextRect || previousDisplay != selectedDisplay {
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
            otherView.hoveredWindowRect = nil
            if $0 !== panel { otherView.selection = nil }
        }
        view.selection = selectedRect
        view.showsRegionCopy = isFinal
        hideAllMagnifiers()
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
        if let display = displaySnapshots.values.first {
            captureSession.begin(display: display)
        }
        for panel in panels {
            (panel.contentView as? SelectionOverlayView)?.selection = nil
        }
        updateWindowHighlights()
    }

    private func beginWindowPointer(at point: CGPoint, on panel: SelectionOverlayPanel?, shiftHeld: Bool) {
        guard acceptsSelectionInput, let panel, let view = panel.contentView as? SelectionOverlayView else { return }
        refreshClosedWindows()
        windowSelectionController?.beginPointer(at: point, display: panel.frame,
                                                displayID: view.displayID,
                                                shiftHeld: shiftHeld && selectedRect == nil)
        updateWindowHighlights()
    }

    private func moveWindowPointer(to point: CGPoint, on panel: SelectionOverlayPanel?) {
        guard acceptsSelectionInput, let panel, let view = panel.contentView as? SelectionOverlayView else { return }
        if let rect = windowSelectionController?.movePointer(to: point, displayID: view.displayID) {
            updateSelection(rect, on: panel, isFinal: false)
            return
        }
        guard selectedRect == nil else { return }
        refreshClosedWindows()
        windowSelectionController?.updatePointer(at: point, display: panel.frame,
                                                displayID: view.displayID)
        updateWindowHighlights()
        view.updateMagnifier(at: point)
    }

    private func endWindowPointer(at point: CGPoint, on panel: SelectionOverlayPanel?, shiftHeld: Bool) {
        guard acceptsSelectionInput, let panel, let view = panel.contentView as? SelectionOverlayView else { return }
        refreshClosedWindows()
        let action = windowSelectionController?.endPointer(at: point, display: panel.frame,
                                                           displayID: view.displayID,
                                                           shiftHeld: shiftHeld) ?? .ignored
        handleWindowAction(action, on: panel)
        updateWindowHighlights()
    }

    private func windowShiftChanged(_ held: Bool) {
        guard sessionActive, acceptsSelectionInput, selectedRect == nil else { return }
        refreshClosedWindows()
        if let action = windowSelectionController?.setShiftHeld(held) {
            handleWindowAction(action)
            updateWindowHighlights()
        }
    }

    private func handleWindowAction(_ action: FinepinWindowSelectionController.Action,
                                    on panel: SelectionOverlayPanel? = nil) {
        switch action {
        case .ignored, .toggled:
            return
        case let .region(rect):
            updateSelection(rect, on: panel)
        case let .desktop(point):
            guard selectedRect == nil, let panel, isExposedDesktopPoint(point, below: panel) else { return }
            selectFullScreen(on: panel)
        case let .confirmed(ids):
            guard acceptsSelectionInput, selectedRect == nil else { return }
            let token = sessionToken
            hideAllMagnifiers()
            windowCaptureTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let image = await self.captureWindowImage(ids: ids, token: token)
                guard !Task.isCancelled, self.isCurrentSession(token) else {
                    return
                }
                self.windowCaptureTask = nil
                guard let image else {
                    self.handleWindowCaptureFailure()
                    return
                }
                self.pendingWindowCaptureImage = image
                for panel in self.panels {
                    guard let view = panel.contentView as? SelectionOverlayView else { continue }
                    view.windowSelectionMode = false
                    view.previewImage = image
                    view.selectedWindowRects = []
                    view.hoveredWindowRect = nil
                    view.windowSelectionMessage = String(localized: "capture.window.ready")
                    view.showsWaitingHint = false
                }
            }
        case .selectionFailed:
            clearWindowSelectionState()
            let alert = NSAlert()
            alert.messageText = String(localized: "capture.window.failure.title")
            alert.informativeText = String(localized: "capture.window.failure.message")
            alert.addButton(withTitle: String(localized: "capture.window.failure.dismiss"))
            alert.runModal()
        }
    }

    private func captureWindowImage(ids: Set<UInt32>, token: UUID) async -> CGImage? {
        guard !ids.isEmpty, isCurrentSession(token), !Task.isCancelled else { return nil }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false,
                                                                            onScreenWindowsOnly: true)
        } catch {
            if !Task.isCancelled { NSLog("Finepin: unable to enumerate windows for capture: \(error)") }
            return nil
        }
        guard isCurrentSession(token), !Task.isCancelled else { return nil }

        let contentWindows = Dictionary(uniqueKeysWithValues: content.windows.map { ($0.windowID, $0) })
        let selectedEntries = windowEntries.filter { ids.contains($0.id) }
        guard selectedEntries.count == ids.count else { return nil }
        let spaces = displayCoordinateSpaces()
        let windows: [FinepinWindowCaptureWindow]
        do {
            guard isCurrentSession(token), !Task.isCancelled else { return nil }
            windows = try selectedEntries.compactMap { entry in
                guard let contentWindow = contentWindows[entry.id] else { return nil }
                // ScreenCaptureKit does not expose a separately measured shadow
                // alpha frame here. Keep the metadata estimate explicit until a
                // desktop pixel readback proves the coordinate conversion.
                let quartzRenderedFrame = contentWindow.frame
                let renderedFrame = appKitBounds(fromQuartzBounds: quartzRenderedFrame,
                                                 spaces: spaces).union(entry.bounds)
                let center = CGPoint(x: renderedFrame.midX, y: renderedFrame.midY)
                let screen = NSScreen.screens.first(where: { $0.frame.contains(center) })
                    ?? NSScreen.screens.first(where: { $0.frame.intersects(renderedFrame) })
                guard let displayID = screen.flatMap(displayID(for:)) else { return nil }
                return try FinepinWindowCaptureWindow(
                    id: entry.id,
                    contentFrame: entry.bounds,
                    renderedFrame: renderedFrame,
                    screenIdentifier: "display-\(displayID)",
                    backingScale: screen?.backingScaleFactor ?? 1,
                    shadowSource: .explicit)
            }
            .sorted { lhs, rhs in
                guard let left = windowEntries.firstIndex(where: { $0.id == lhs.id }),
                      let right = windowEntries.firstIndex(where: { $0.id == rhs.id }) else { return false }
                return left > right
            }
        } catch {
            NSLog("Finepin: invalid window metadata: \(error)")
            return nil
        }

        let availableIDs = Set(content.windows.map(\.windowID))
        let plan: FinepinWindowCapturePlan
        do {
            plan = try FinepinWindowCapturePlan(windowsBackToFront: windows,
                                                selectedIDs: ids,
                                                availableWindowIDs: availableIDs)
        } catch {
            NSLog("Finepin: unable to build window capture plan: \(error)")
            return nil
        }

        var images: [UInt32: CGImage] = [:]
        for placement in plan.placements {
            guard isCurrentSession(token), !Task.isCancelled else { return nil }
            guard let contentWindow = contentWindows[placement.id] else { return nil }
            let filter = SCContentFilter(desktopIndependentWindow: contentWindow)
            let configuration = SCStreamConfiguration()
            configuration.width = placement.sourcePixelSize.width
            configuration.height = placement.sourcePixelSize.height
            configuration.showsCursor = false
            do {
                images[placement.id] = try await SCScreenshotManager.captureImage(
                    contentFilter: filter,
                    configuration: configuration)
            } catch {
                if !Task.isCancelled { NSLog("Finepin: failed to capture window \(placement.id): \(error)") }
                return nil
            }
            guard isCurrentSession(token), !Task.isCancelled else { return nil }
        }

        let pixelSize = plan.canvasPixelSize
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil,
                                       width: pixelSize.width,
                                       height: pixelSize.height,
                                       bitsPerComponent: 8,
                                       bytesPerRow: 0,
                                       space: colorSpace,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.setFillColor(CGColor(colorSpace: colorSpace,
                                     components: [1, 1, 1, 1])!)
        context.fill(CGRect(x: 0, y: 0,
                            width: pixelSize.width,
                            height: pixelSize.height))
        for placement in plan.placements {
            guard let image = images[placement.id] else { return nil }
            context.draw(image, in: placement.pixelFrame)
        }
        return context.makeImage()
    }

    private func presentWindowSavePanel(for image: CGImage) {
        guard savePanel == nil else { return }
        guard let captureURL = writeTemporaryPNG(image: image) else {
            presentWindowCaptureFailure()
            return
        }
        if let pendingWindowCaptureURL {
            try? FileManager.default.removeItem(at: pendingWindowCaptureURL)
        }
        pendingWindowCaptureURL = captureURL
        let panel = NSSavePanel()
        savePanel = panel
        let token = sessionToken
        panel.title = String(localized: "capture.save.title")
        panel.nameFieldStringValue = defaultFilename()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.begin { [weak self, weak panel] response in
            Task { @MainActor in
                guard let self, let panel else {
                    try? FileManager.default.removeItem(at: captureURL)
                    return
                }
                guard self.isCurrentSession(token), self.savePanel === panel else {
                    try? FileManager.default.removeItem(at: captureURL)
                    return
                }
                self.savePanel = nil
                guard response == .OK, let destinationURL = panel.url else {
                    try? FileManager.default.removeItem(at: captureURL)
                    self.pendingWindowCaptureURL = nil
                    return
                }
                do {
                    if FileManager.default.fileExists(atPath: destinationURL.path) {
                        _ = try FileManager.default.replaceItemAt(destinationURL,
                                                                   withItemAt: captureURL)
                    } else {
                        try FileManager.default.moveItem(at: captureURL, to: destinationURL)
                    }
                    self.pendingWindowCaptureURL = nil
                    self.endSession()
                } catch {
                    self.presentWindowSaveFailure()
                }
            }
        }
    }

    private func presentWindowSaveFailure() {
        let alert = NSAlert()
        alert.messageText = String(localized: "capture.save.failure.title")
        alert.informativeText = String(localized: "capture.save.failure.message")
        alert.addButton(withTitle: String(localized: "capture.save.failure.retry"))
        alert.addButton(withTitle: String(localized: "capture.permission.cancel"))
        if alert.runModal() == .alertFirstButtonReturn, let image = pendingWindowCaptureImage {
            presentWindowSavePanel(for: image)
        } else {
            removePendingWindowCaptureURL()
            clearWindowSelectionState()
        }
    }

    private func removePendingWindowCaptureURL() {
        guard let pendingWindowCaptureURL else { return }
        try? FileManager.default.removeItem(at: pendingWindowCaptureURL)
        self.pendingWindowCaptureURL = nil
    }

    private func clearWindowSelectionState() {
        for panel in panels {
            guard let view = panel.contentView as? SelectionOverlayView else { continue }
            view.windowSelectionMode = pendingWindowCaptureImage == nil
                && windowSelectionController != nil
            view.previewImage = pendingWindowCaptureImage
            view.selectedWindowRects = []
            view.hoveredWindowRect = nil
            view.windowSelectionMessage = pendingWindowCaptureImage == nil
                ? nil
                : String(localized: "capture.window.ready")
            view.setMagnifierVisible(pendingWindowCaptureImage == nil)
            view.showsWaitingHint = pendingWindowCaptureImage == nil && selectedRect == nil
        }
    }

    private func changeMagnifierZoom(on panel: SelectionOverlayPanel?, increasing: Bool) {
        guard let view = panel?.contentView as? SelectionOverlayView else { return }
        view.changeMagnifierZoom(increasing: increasing)
    }

    private func hideAllMagnifiers() {
        for panel in panels {
            (panel.contentView as? SelectionOverlayView)?.setMagnifierVisible(false)
        }
    }

    private func copyMagnifierColor(on panel: SelectionOverlayPanel?) {
        guard let view = panel?.contentView as? SelectionOverlayView,
              view.copyMagnifierColor(to: .general) else { return }
        cancelSession()
    }

    private func updateWindowHighlights() {
        guard acceptsSelectionInput, selectedRect == nil, let controller = windowSelectionController else { return }
        let selectedIDs = controller.selectedWindowIDs
        for panel in panels {
            guard let view = panel.contentView as? SelectionOverlayView else { continue }
            view.windowSelectionMode = true
            view.selectedWindowRects = selectedIDs.compactMap { id in
                guard let entry = windowEntries.first(where: { $0.id == id }) else { return nil }
                return localWindowRect(entry.bounds, in: panel.frame)
            }
            view.hoveredWindowRect = controller.hoveredWindowID.flatMap { id in
                guard let entry = windowEntries.first(where: { $0.id == id }) else { return nil }
                return localWindowRect(entry.bounds, in: panel.frame)
            }
            view.showsWaitingHint = selectedIDs.isEmpty
            view.setMagnifierVisible(selectedIDs.isEmpty
                && !controller.isSelectingMultiple
                && view.windowSelectionMessage == nil)
        }
    }

    private func localWindowRect(_ bounds: CGRect, in display: CGRect) -> CGRect? {
        let clipped = bounds.intersection(display)
        guard !clipped.isEmpty else { return nil }
        return clipped.offsetBy(dx: -display.minX, dy: -display.minY)
    }

    private func refreshClosedWindows() {
        guard let controller = windowSelectionController else { return }
        var closedSelected = false
        let liveIDs = Set((CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
                           as? [[String: Any]] ?? []).compactMap {
            $0[kCGWindowNumber as String] as? UInt32
        })
        var updated = controller
        for entry in windowEntries where !liveIDs.contains(entry.id) {
            closedSelected = closedSelected || updated.selectedWindowIDs.contains(entry.id)
            updated.exclude(entry.id)
        }
        windowSelectionController = updated
        if closedSelected, let action = windowSelectionController?.releaseShift() {
            handleWindowAction(action)
            updateWindowHighlights()
        }
    }

    private func makeWindowSelectionController() {
        let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let spaces = displayCoordinateSpaces()
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let dockPIDs = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
            .map(\.processIdentifier))
        let screens = NSScreen.screens
        windowEntries = infos.compactMap { info in
            guard let rawID = info[kCGWindowNumber as String] as? UInt32,
                  let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let quartzBounds = CGRect(dictionaryRepresentation: boundsDictionary) else { return nil }
            let bounds = appKitBounds(fromQuartzBounds: quartzBounds, spaces: spaces)
            let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t
            guard ownerPID != currentPID else { return nil }
            let ownerName = info[kCGWindowOwnerName as String] as? String ?? ""
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            let alpha = info[kCGWindowAlpha as String] as? CGFloat ?? 1
            let isOnscreen = info[kCGWindowIsOnscreen as String] as? Bool ?? true
            let isDock = ownerPID.map(dockPIDs.contains) ?? false
            let blockingOwner = isDock || ["SystemUIServer", "NotificationCenter", "ControlCenter"].contains(ownerName)
            // The Dock can publish a display-sized tracking window above every app.
            // Only the reserved edges of that surface should block a window click.
            let passThroughAreas = isDock && layer == CGWindowLevelForKey(.dockWindow)
                ? screens.filter { bounds.contains($0.frame) }.map(\.visibleFrame)
                : []
            return FinepinWindowTargets.Entry(id: rawID, bounds: bounds,
                                              visible: isOnscreen && alpha > 0,
                                              blockingSurface: layer != 0 || blockingOwner,
                                              passThroughAreas: passThroughAreas)
        }
        let targets = FinepinWindowTargets(frontToBack: windowEntries)
        windowSelectionController = FinepinWindowSelectionController(targets: targets)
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
                  let quartzBounds = CGRect(dictionaryRepresentation: boundsDictionary) else { continue }
            let bounds = appKitBounds(fromQuartzBounds: quartzBounds,
                                      spaces: displayCoordinateSpaces())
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
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard RegionSelectionPolicy.allowsFullScreen(mouseButtonsDown: NSEvent.pressedMouseButtons,
                                                     hasModifier: !modifiers.isEmpty),
              selectedRect == nil else { return }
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
        if let pendingWindowCaptureImage {
            presentWindowSavePanel(for: pendingWindowCaptureImage)
            return
        }
        guard let panel,
              let view = panel.contentView as? SelectionOverlayView,
              let selection = selectedRect,
              selection.width > 0,
              selection.height > 0,
              selectedDisplay == view.displayID else { return }
        view.selection = selection
        hideAllMagnifiers()
        guard captureSession.beginSaving() else { return }
        presentSavePanel(for: view.image, selection: selection, in: view.bounds)
    }

    private func presentSavePanel(for image: CGImage, selection: CGRect, in bounds: CGRect) {
        guard savePanel == nil else { return }
        if pendingCaptureURL == nil {
            pendingCaptureURL = writeTemporaryPNG(image: image, selection: selection, in: bounds)
            pendingOutput = makeLastSelection(selection: selection, in: bounds)
        }
        guard let captureURL = pendingCaptureURL else {
            captureSession.failSaving()
            presentSaveFailureAlert()
            return
        }
        let panel = NSSavePanel()
        savePanel = panel
        let token = sessionToken
        panel.title = String(localized: "capture.save.title")
        panel.nameFieldStringValue = defaultFilename()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.begin { [weak self, panel] response in
            Task { @MainActor in
                guard let self else {
                    try? FileManager.default.removeItem(at: captureURL)
                    return
                }
                guard self.isCurrentSession(token), self.savePanel === panel else {
                    try? FileManager.default.removeItem(at: captureURL)
                    return
                }
                self.savePanel = nil
                guard response == .OK, let destinationURL = panel.url else {
                    self.captureSession.cancelSaving()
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
        guard let data = pngData(image: image, selection: selection, in: bounds) else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Finepin-\(UUID().uuidString)")
            .appendingPathExtension("png")
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return url
    }

    private func pngData(image: CGImage, selection: CGRect, in bounds: CGRect) -> Data? {
        guard let pixelRect = pixelRect(for: selection, in: bounds),
              let cropped = image.cropping(to: pixelRect) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, cropped, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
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
            captureSession.succeed(.pngSaved)
            endSession()
        } catch {
            captureSession.failSaving()
            presentSaveFailureAlert()
            NSLog("Finepin: failed to save region capture: \(error)")
        }
    }

    private func presentSaveFailureAlert() {
        let alert = NSAlert()
        alert.messageText = String(localized: "capture.save.failure.title")
        alert.informativeText = String(localized: "capture.save.failure.message")
        alert.addButton(withTitle: String(localized: "capture.save.failure.retry"))
        alert.addButton(withTitle: String(localized: "capture.permission.cancel"))
        if alert.runModal() == .alertFirstButtonReturn {
            retrySavePanel()
        } else {
            cancelSession()
        }
    }

    private func retrySavePanel() {
        guard let selectedDisplay,
              let panel = panels.first(where: { ($0.contentView as? SelectionOverlayView)?.displayID == selectedDisplay }),
              let view = panel.contentView as? SelectionOverlayView,
              let selection = selectedRect else { return }
        guard captureSession.retrySaving() else { return }
        presentSavePanel(for: view.image, selection: selection, in: view.bounds)
    }

    private func copyCapture(on panel: SelectionOverlayPanel?) {
        guard savePanel == nil else { return }
        if let image = pendingWindowCaptureImage {
            copyWindowCapture(image)
            return
        }
        guard let panel,
              let view = panel.contentView as? SelectionOverlayView,
              let selection = selectedRect,
              selectedDisplay == view.displayID else { return }
        guard captureSession.beginSaving() else { return }
        guard let data = pngData(image: view.image, selection: selection, in: view.bounds) else {
            showCopyFailure(on: panel)
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setData(data, forType: .png) else {
            showCopyFailure(on: panel)
            return
        }
        if let output = makeLastSelection(selection: selection, in: view.bounds) {
            lastSelectionStore.commitSuccessfulOutput(output)
        }
        guard captureSession.succeed(.copiedToClipboard) else { return }
        endSession()
    }

    private func showCopyFailure(on panel: SelectionOverlayPanel) {
        let alert = NSAlert()
        alert.messageText = String(localized: "capture.copy.failure.title")
        alert.informativeText = String(localized: "capture.copy.failure.message")
        alert.addButton(withTitle: String(localized: "capture.copy.failure.retry"))
        alert.addButton(withTitle: String(localized: "capture.permission.cancel"))
        let token = sessionToken
        alert.beginSheetModal(for: panel) { [weak self] response in
            guard let self, self.isCurrentSession(token) else { return }
            if response == .alertFirstButtonReturn {
                self.captureSession.cancelSaving()
            } else {
                self.cancelSession()
            }
        }
    }

    private func cancelSession() {
        savePanel?.orderOut(nil)
        savePanel = nil
        captureSession.cancel()
        endSession()
    }

    private func copyWindowCapture(_ image: CGImage) {
        guard let data = pngData(image: image) else {
            handleWindowCaptureFailure()
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setData(data, forType: .png) else {
            handleWindowCaptureFailure()
            return
        }
        endSession()
    }

    private func openEditor(on panel: SelectionOverlayPanel?) {
        guard windowCaptureTask == nil, savePanel == nil else { return }
        // The current main branch has no Finepin editor host. This command hands
        // the PNG to the system's registered image editor and is not an
        // EditorHandoffCoordinator transition.
        let image: CGImage?
        if let pendingWindowCaptureImage {
            image = pendingWindowCaptureImage
        } else if let panel,
                  let view = panel.contentView as? SelectionOverlayView,
                  let selection = selectedRect,
                  selectedDisplay == view.displayID,
                  let pixelRect = pixelRect(for: selection, in: view.bounds) {
            image = view.image.cropping(to: pixelRect)
        } else {
            image = nil
        }
        guard let image, let url = writeTemporaryPNG(image: image) else {
            handleWindowCaptureFailure()
            return
        }
        pendingEditorURL = url
        guard NSWorkspace.shared.open(url) else {
            removePendingEditorURL()
            handleWindowCaptureFailure()
            return
        }
        scheduleEditorCleanup(for: url)
        pendingEditorURL = nil
        endSession()
    }

    private func pngData(image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private func writeTemporaryPNG(image: CGImage) -> URL? {
        guard let data = pngData(image: image) else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Finepin-Window-\(UUID().uuidString)")
            .appendingPathExtension("png")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    private func presentWindowCaptureFailure() {
        let alert = NSAlert()
        alert.messageText = String(localized: "capture.window.failure.title")
        alert.informativeText = String(localized: "capture.window.failure.message")
        alert.addButton(withTitle: String(localized: "capture.window.failure.dismiss"))
        alert.runModal()
    }

    private func handleWindowCaptureFailure() {
        windowCaptureTask?.cancel()
        windowCaptureTask = nil
        removePendingEditorURL()
        pendingWindowCaptureImage = nil
        if let pendingWindowCaptureURL {
            try? FileManager.default.removeItem(at: pendingWindowCaptureURL)
            self.pendingWindowCaptureURL = nil
        }
        clearWindowSelectionState()
        presentWindowCaptureFailure()
    }

    private func removePendingEditorURL() {
        guard let pendingEditorURL else { return }
        try? FileManager.default.removeItem(at: pendingEditorURL)
        self.pendingEditorURL = nil
    }

    private func scheduleEditorCleanup(for url: URL) {
        editorCleanupTasks[url]?.cancel()
        editorCleanupTasks[url] = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 30_000_000_000)
            } catch {
                return
            }
            try? FileManager.default.removeItem(at: url)
            self?.editorCleanupTasks[url] = nil
        }
    }

    private func removeAllEditorTemporaryFiles() {
        let scheduledURLs = Array(editorCleanupTasks.keys)
        editorCleanupTasks.values.forEach { $0.cancel() }
        editorCleanupTasks.removeAll()
        for url in scheduledURLs {
            try? FileManager.default.removeItem(at: url)
        }
        removePendingEditorURL()
    }

    private func endSession() {
        let application = clearSessionState()
        application?.activate()
    }

    private func clearSessionState() -> NSRunningApplication? {
        snapshotTask?.cancel()
        snapshotTask = nil
        windowCaptureTask?.cancel()
        windowCaptureTask = nil
        removePendingEditorURL()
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
        if let pendingWindowCaptureURL {
            try? FileManager.default.removeItem(at: pendingWindowCaptureURL)
            self.pendingWindowCaptureURL = nil
        }
        pendingOutput = nil
        pendingWindowCaptureImage = nil
        windowEntries.removeAll()
        windowSelectionController = nil
        selectedDisplay = nil
        selectedRect = nil
        sessionActive = false
        captureSession.cancel()
        captureSession.reset()
        sessionToken = UUID()
        let application = originApplication
        originApplication = nil
        return application
    }

    func cleanupForTermination() {
        removeAllEditorTemporaryFiles()
        _ = clearSessionState()
    }

    private func defaultFilename() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "Finepin-\(formatter.string(from: Date())).png"
    }
}
