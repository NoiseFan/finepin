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
    private var windowEntries: [FinepinWindowTargets.Entry] = []
    private var windowTargets: FinepinWindowTargets?
    private var windowSelectionController: FinepinWindowSelectionController?
    private var windowGestureActive = false
    private var originApplication: NSRunningApplication?
    private var sessionActive = false
    private var sessionToken = UUID()
    private var snapshotTask: Task<Void, Never>?
    private var captureSession = RegionCaptureSession()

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
        if let firstDisplay = captured.first.flatMap({ displaySnapshots[$0.1] }) {
            captureSession.begin(display: firstDisplay)
        }
        makeWindowSelectionController()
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
                                            onPointerDown: { [weak self, weak panel] point, shiftHeld in
                                                self?.beginWindowPointer(at: point, on: panel, shiftHeld: shiftHeld) ?? false
                                            },
                                            onPointerMove: { [weak self, weak panel] point in
                                                self?.moveWindowPointer(to: point, on: panel)
                                            },
                                            onPointerUp: { [weak self, weak panel] point, shiftHeld in
                                                self?.endWindowPointer(at: point, on: panel, shiftHeld: shiftHeld) ?? false
                                            },
                                            onShiftChanged: { [weak self] held in
                                                self?.windowShiftChanged(held)
                                            },
                                            onZoomIn: { [weak self, weak panel] in
                                                self?.changeMagnifierZoom(on: panel, increasing: true)
                                            },
                                            onZoomOut: { [weak self, weak panel] in
                                                self?.changeMagnifierZoom(on: panel, increasing: false)
                                            },
                                            onCopyColor: { [weak self, weak panel] in
                                                self?.copyMagnifierColor(on: panel)
                                            },
                                            onCopyCapture: { [weak self, weak panel] in
                                                self?.copyCapture(on: panel)
                                            },
                                            onFullScreen: { [weak self] event in self?.selectFullScreenAtMouse(event) },
                                            onRestore: { [weak self] event in self?.restoreSelectionAtMouse(event) },
                                            onCancel: { [weak self] in self?.cancelSession() },
                                            onConfirm: { [weak self, weak panel] in
                                                self?.confirmSelection(on: panel)
                                            })
            panel.contentView = view
            view.windowSelectionMode = windowSelectionController != nil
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
        if let lastSelection = makeLastSelection(selection: nextRect, in: view.bounds) {
            _ = captureSession.select(lastSelection)
        }
        panels.forEach {
            guard let otherView = $0.contentView as? SelectionOverlayView else { return }
            otherView.showsWaitingHint = false
            if $0 !== panel { otherView.selection = nil }
        }
        view.selection = selectedRect
        hideAllMagnifiers()
        panel.orderFrontRegardless()
    }

    private func clearSelection() {
        if let pendingCaptureURL {
            try? FileManager.default.removeItem(at: pendingCaptureURL)
            self.pendingCaptureURL = nil
        }
        pendingOutput = nil
        windowEntries.removeAll()
        windowTargets = nil
        windowSelectionController = nil
        windowGestureActive = false
        selectedDisplay = nil
        selectedRect = nil
        if let display = displaySnapshots.values.first {
            captureSession.begin(display: display)
        }
        panels.forEach {
            guard let view = $0.contentView as? SelectionOverlayView else { return }
            view.selection = nil
            view.setMagnifierVisible(true)
            view.showsWaitingHint = true
        }
    }

    private func handleClick(at point: CGPoint, on panel: SelectionOverlayPanel?) {
        guard let panel, isExposedDesktopPoint(point, below: panel) else { return }
        selectFullScreen(on: panel)
    }

    private func beginWindowPointer(at point: CGPoint, on panel: SelectionOverlayPanel?, shiftHeld: Bool) -> Bool {
        guard let panel, let view = panel.contentView as? SelectionOverlayView,
              let windowTargets else { return false }
        refreshClosedWindows()
        let target = windowTargets.target(at: point, from: panel.frame)
        windowGestureActive = target != nil && target != .desktop
            || shiftHeld || (windowSelectionController?.isSelectingMultiple ?? false)
        windowSelectionController?.beginPointer(at: point, display: panel.frame,
                                                displayID: view.displayID, shiftHeld: shiftHeld)
        if windowGestureActive {
            for panel in panels {
                (panel.contentView as? SelectionOverlayView)?.windowSelectionMessage = nil
            }
        }
        if windowGestureActive { hideAllMagnifiers() }
        view.setMagnifierVisible(!windowGestureActive)
        view.updateMagnifier(at: point)
        updateWindowHighlights()
        return windowGestureActive
    }

    private func moveWindowPointer(to point: CGPoint, on panel: SelectionOverlayPanel?) {
        guard let panel, let view = panel.contentView as? SelectionOverlayView else { return }
        view.updateMagnifier(at: point)
        refreshClosedWindows()
        windowSelectionController?.updatePointer(at: point, display: panel.frame,
                                                 displayID: view.displayID)
        updateWindowHighlights()
    }

    private func endWindowPointer(at point: CGPoint, on panel: SelectionOverlayPanel?, shiftHeld: Bool) -> Bool {
        guard let panel, let view = panel.contentView as? SelectionOverlayView else { return false }
        refreshClosedWindows()
        let action = windowSelectionController?.endPointer(at: point, display: panel.frame,
                                                           displayID: view.displayID,
                                                           shiftHeld: shiftHeld) ?? .ignored
        let consumed = windowGestureActive
        windowGestureActive = false
        handleWindowAction(action)
        updateWindowHighlights()
        return consumed
    }

    private func windowShiftChanged(_ held: Bool) {
        guard sessionActive else { return }
        refreshClosedWindows()
        if let action = windowSelectionController?.setShiftHeld(held) {
            handleWindowAction(action)
            updateWindowHighlights()
        }
    }

    private func handleWindowAction(_ action: FinepinWindowSelectionController.Action) {
        switch action {
        case .ignored, .toggled:
            return
        case let .confirmed(ids):
            Task { @MainActor [weak self] in
                guard let self, let image = await self.captureWindowImage(ids: ids) else {
                    self?.handleWindowCaptureFailure()
                    return
                }
                self.pendingWindowCaptureImage = image
                for panel in self.panels {
                    guard let view = panel.contentView as? SelectionOverlayView else { continue }
                    view.windowSelectionMode = false
                    view.selectedWindowRects = []
                    view.hoveredWindowRect = nil
                    view.windowSelectionMessage = nil
                    view.showsWaitingHint = false
                }
                self.hideAllMagnifiers()
                self.presentWindowSavePanel(for: image)
            }
        case .selectionFailed:
            handleWindowCaptureFailure()
        }
    }

    private func handleWindowCaptureFailure() {
        clearWindowSelectionState()
        let alert = NSAlert()
        alert.messageText = String(localized: "capture.window.failure.title")
        alert.informativeText = String(localized: "capture.window.failure.message")
        alert.addButton(withTitle: String(localized: "capture.window.failure.dismiss"))
        alert.runModal()
    }

    private func captureWindowImage(ids: Set<UInt32>) async -> CGImage? {
        let liveInfos = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
            as? [[String: Any]] ?? []
        let liveIDs = Set(liveInfos.compactMap { $0[kCGWindowNumber as String] as? UInt32 })
        let windows: [FinepinWindowCaptureWindow]
        do {
            windows = try windowEntries.compactMap { entry in
                guard ids.contains(entry.id) else { return nil }
                return try FinepinWindowCaptureWindow(id: entry.id, contentFrame: entry.bounds)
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
        let plan: FinepinWindowCapturePlan
        do {
            plan = try FinepinWindowCapturePlan(windowsBackToFront: windows,
                                                selectedIDs: ids,
                                                availableWindowIDs: liveIDs)
        } catch {
            NSLog("Finepin: unable to build window capture plan: \(error)")
            return nil
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            NSLog("Finepin: unable to enumerate windows for capture: \(error)")
            return nil
        }
        let contentWindows = Dictionary(uniqueKeysWithValues: content.windows.map { ($0.windowID, $0) })
        var images: [UInt32: CGImage] = [:]
        for window in plan.windowsBackToFront {
            guard let contentWindow = contentWindows[window.id] else {
                NSLog("Finepin: window \(window.id) is no longer available")
                return nil
            }
            let filter = SCContentFilter(desktopIndependentWindow: contentWindow)
            let configuration = SCStreamConfiguration()
            configuration.width = max(1, Int(ceil(window.contentFrame.width * max(1, NSScreen.screens.map { $0.backingScaleFactor }.max() ?? 1))))
            configuration.height = max(1, Int(ceil(window.contentFrame.height * max(1, NSScreen.screens.map { $0.backingScaleFactor }.max() ?? 1))))
            configuration.showsCursor = false
            let image: CGImage
            do {
                image = try await SCScreenshotManager.captureImage(contentFilter: filter,
                                                                    configuration: configuration)
            } catch {
                NSLog("Finepin: failed to capture window \(window.id): \(error)")
                return nil
            }
            images[window.id] = image
        }

        let scale = max(1, NSScreen.screens.map { $0.backingScaleFactor }.max() ?? 1)
        let width = Int(ceil(plan.canvasBounds.width * scale))
        let height = Int(ceil(plan.canvasBounds.height * scale))
        guard width > 0, height > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for placement in plan.placements {
            guard let image = images[placement.id] else { return nil }
            let rect = CGRect(x: placement.canvasOrigin.x * scale,
                              y: placement.canvasOrigin.y * scale,
                              width: placement.renderedFrame.width * scale,
                              height: placement.renderedFrame.height * scale)
            context.draw(image, in: rect)
        }
        return context.makeImage()
    }

    private func presentWindowSavePanel(for image: CGImage) {
        guard savePanel == nil else { return }
        guard let data = pngData(image: image) else {
            handleWindowCaptureFailure()
            return
        }
        if let pendingCaptureURL {
            try? FileManager.default.removeItem(at: pendingCaptureURL)
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Finepin-Window-\(UUID().uuidString)")
            .appendingPathExtension("png")
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            handleWindowCaptureFailure()
            return
        }
        pendingCaptureURL = url
        let panel = NSSavePanel()
        savePanel = panel
        panel.title = String(localized: "capture.save.title")
        panel.nameFieldStringValue = defaultWindowFilename()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.begin { [weak self] response in
            Task { @MainActor in
                guard let self else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                self.savePanel = nil
                guard response == .OK, let destinationURL = panel.url else { return }
                self.saveCapture(from: url, to: destinationURL)
            }
        }
    }

    private func clearWindowSelectionState() {
        windowGestureActive = false
        for panel in panels {
            guard let view = panel.contentView as? SelectionOverlayView else { continue }
            view.selectedWindowRects = []
            view.hoveredWindowRect = nil
            view.windowSelectionMessage = nil
            view.setMagnifierVisible(true)
            if selectedRect == nil { view.showsWaitingHint = true }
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
        guard let windowTargets, let controller = windowSelectionController else { return }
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
            if selectedRect == nil {
                view.showsWaitingHint = selectedIDs.isEmpty
                view.setMagnifierVisible(selectedIDs.isEmpty
                    && !controller.isSelectingMultiple
                    && view.windowSelectionMessage == nil)
            }
        }
        _ = windowTargets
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
        for entry in windowEntries where !liveIDs.contains(entry.id) {
            closedSelected = closedSelected || controller.selectedWindowIDs.contains(entry.id)
            var updated = controller
            updated.exclude(entry.id)
            windowSelectionController = updated
        }
        if closedSelected, let action = windowSelectionController?.releaseShift() {
            handleWindowAction(action)
            updateWindowHighlights()
        }
    }

    private func makeWindowSelectionController() {
        let infos = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
            as? [[String: Any]] ?? []
        let currentPID = ProcessInfo.processInfo.processIdentifier
        windowEntries = infos.compactMap { info in
            guard let rawID = info[kCGWindowNumber as String] as? UInt32,
                  let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary) else { return nil }
            let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t
            guard ownerPID != currentPID else { return nil }
            let ownerName = info[kCGWindowOwnerName as String] as? String ?? ""
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            let alpha = info[kCGWindowAlpha as String] as? CGFloat ?? 1
            let isOnscreen = info[kCGWindowIsOnscreen as String] as? Bool ?? true
            let blockingOwner = ["Dock", "SystemUIServer", "NotificationCenter", "ControlCenter"].contains(ownerName)
            return FinepinWindowTargets.Entry(id: rawID, bounds: bounds,
                                              visible: isOnscreen && alpha > 0,
                                              blockingSurface: layer != 0 || blockingOwner)
        }
        windowTargets = FinepinWindowTargets(frontToBack: windowEntries)
        if let windowTargets {
            windowSelectionController = FinepinWindowSelectionController(targets: windowTargets)
        }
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

    private func pngData(image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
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
        if alert.runModal() == .alertFirstButtonReturn {
            retrySavePanel()
        }
    }

    private func retrySavePanel() {
        if let image = pendingWindowCaptureImage {
            presentWindowSavePanel(for: image)
            return
        }
        guard let selectedDisplay,
              let panel = panels.first(where: { ($0.contentView as? SelectionOverlayView)?.displayID == selectedDisplay }),
              let view = panel.contentView as? SelectionOverlayView,
              let selection = selectedRect else { return }
        captureSession.retrySaving()
        presentSavePanel(for: view.image, selection: selection, in: view.bounds)
    }

    private func copyCapture(on panel: SelectionOverlayPanel?) {
        if selectedRect == nil, let image = pendingWindowCaptureImage,
           let data = pngData(image: image) {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.setData(data, forType: .png) else {
                handleWindowCaptureFailure()
                return
            }
            endSession()
            return
        }
        guard let panel,
              let view = panel.contentView as? SelectionOverlayView,
              let selection = selectedRect,
              selectedDisplay == view.displayID,
              let data = pngData(image: view.image, selection: selection, in: view.bounds) else {
            presentSaveFailureAlert()
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setData(data, forType: .png) else {
            captureSession.failSaving()
            presentSaveFailureAlert()
            return
        }
        if let pendingOutput {
            lastSelectionStore.commitSuccessfulOutput(pendingOutput)
        } else if let output = makeLastSelection(selection: selection, in: view.bounds) {
            lastSelectionStore.commitSuccessfulOutput(output)
        }
        captureSession.succeed(.copiedToClipboard)
        endSession()
    }

    private func cancelSession() {
        savePanel?.orderOut(nil)
        savePanel = nil
        captureSession.cancel()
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
        pendingWindowCaptureImage = nil
        windowEntries.removeAll()
        windowTargets = nil
        windowSelectionController = nil
        windowGestureActive = false
        selectedDisplay = nil
        selectedRect = nil
        sessionActive = false
        captureSession.reset()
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
        pendingWindowCaptureImage = nil
        selectedDisplay = nil
        selectedRect = nil
        sessionActive = false
        captureSession.reset()
        sessionToken = UUID()
        originApplication = nil
    }

    private func defaultFilename() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "Finepin-\(formatter.string(from: Date())).png"
    }

    private func defaultWindowFilename() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "Finepin-Window-\(formatter.string(from: Date())).png"
    }
}
