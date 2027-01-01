import AppKit
import CoreGraphics
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor
final class RegionCaptureController: NSObject {
    private var panels: [SelectionOverlayPanel] = []
    private var snapshots: [CGDirectDisplayID: CGImage] = [:]
    private var displaySignatures: [CGDirectDisplayID: PinDisplaySignature] = [:]
    private var displaySnapshots: [CGDirectDisplayID: DisplaySnapshot] = [:]
    private var selectedDisplay: CGDirectDisplayID?
    private var selectedRect: CGRect?
    private var savePanel: NSSavePanel?
    private struct WindowBitmap {
        let image: CGImage
        let outputScale: CGFloat
    }
    private var windowActions: WindowActionsView? { panels.first?.contentView as? WindowActionsView }
    private var copyingWindow = false
    private var windowEntries: [FinepinWindowTargets.Entry] = []
    private var windowSelectionController: FinepinWindowSelectionController?
    private var originApplication: NSRunningApplication?
    private weak var originSettings: NSWindow?
    private let destinationPreferences: CaptureDestinationPreferences
    private let picker: SystemCapturePicker
    private struct Request {
        let destination: ManualCapture.Destination
        let display: CGDirectDisplayID?
        let styles: ShapeMarkup
    }
    private var request: Request?
    private var sessionActive: Bool { request != nil || snapshotTask != nil || !panels.isEmpty }
    private var sessionToken = UUID()
    private var snapshotTask: Task<Void, Never>?
    private var windowCaptureTask: Task<Void, Never>?
    private var windowCaptureHelp: (panel: SelectionOverlayPanel, previous: String?, temporary: String)?
    private var windowFailureAlert: NSAlert?
    private var captureSession = RegionCaptureSession()
    private var editor: ScreenshotEditor?
    private var pins: [ObjectIdentifier: PinWindow] = [:]
    private weak var openingPin: PinWindow?
    private let stylePreferences: CaptureStylePreferences
    private let pinPreferences: PinPreferences
    private let makeStream: (PinSource) -> PinVideoStream
    private var sessionMode = PinMode.still
    private var pendingLive: LivePinSession?
    private let scrollEnvironment: ScrollRegionEnvironment
    private var scrolling: ScrollRegionCapture?
    private var regionOnly = false

    private let outputDirectory: URL
    private let regionClipboard: NSPasteboard

    init(outputDirectory: URL = .desktopDirectory, regionClipboard: NSPasteboard = .general,
         destinationPreferences: CaptureDestinationPreferences = CaptureDestinationPreferences(),
         picker: SystemCapturePicker = SystemCapturePicker(),
         pinPreferences: PinPreferences = PinPreferences(),
         stylePreferences: CaptureStylePreferences = CaptureStylePreferences(),
         scrollEnvironment: ScrollRegionEnvironment = ScrollRegionEnvironment(),
         makeStream: @escaping (PinSource) -> PinVideoStream = { DisplayPinStream(source: $0) }) {
        self.destinationPreferences = destinationPreferences
        self.picker = picker
        self.scrollEnvironment = scrollEnvironment
        self.pinPreferences = pinPreferences
        self.stylePreferences = stylePreferences
        self.makeStream = makeStream
        self.outputDirectory = outputDirectory
        self.regionClipboard = regionClipboard
    }

    @objc func captureRegion() { capture(.region) }

    func capture(_ kind: ManualCapture, from settings: NSWindow? = nil) {
        if let editor {
            editor.bringForward()
            return
        }
        guard !sessionActive else { return }
        // Snapshot the display at the button press, before ordering settings
        // out or waiting for the system screen recording permission check.
        let display = kind == .fullScreen ? CaptureDisplay.at(NSEvent.mouseLocation)?.id : nil
        guard hasScreenRecordingAccess() else { return }
        if kind == .fullScreen && display == nil { showCaptureFailure(); return }
        let token = UUID()
        sessionToken = token
        sessionMode = pinPreferences.mode
        let destination = destinationPreferences.destination
        request = Request(destination: destination, display: display, styles: stylePreferences.snapshot())
        originApplication = NSWorkspace.shared.frontmostApplication
        if let settings, settings.isVisible {
            originSettings = settings
            settings.orderOut(nil)
        }
        switch kind.route(to: destination) {
        case .regionOverlay, .display:
            snapshotTask = Task { @MainActor [weak self] in await self?.captureSnapshots(token: token) }
        case .picker(let mode):
            picker.start(mode) { [weak self] result in
                guard let self, self.isCurrentSession(token), let request = self.request else { return }
                switch result {
                case .cancelled: self.cancelSession()
                case .failed: self.captureFailed()
                case let .selected(image, display, scale):
                    if request.destination == .editor {
                        self.openDirectEditor(image, scale: scale, display: display.id, styles: request.styles)
                    } else {
                        let panel = SelectionOverlayPanel(frame: display.frame)
                        self.installWindowActions(image, outputScale: scale, styles: request.styles, on: panel)
                        panel.orderFrontRegardless()
                        panel.makeKey()
                    }
                }
            }
        }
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

    private func captureFailed() {
        cancelSession()
        showCaptureFailure()
    }

    private func showCaptureFailure() {
        let alert = NSAlert()
        alert.messageText = String(localized: "capture.failed.title", table: "CaptureSettings")
        alert.informativeText = String(localized: "capture.failed.message", table: "CaptureSettings")
        alert.runModal()
    }

    struct FrozenDisplay {
        let frame: CGRect
        let scale: CGFloat
        let id: CGDirectDisplayID
        let image: CGImage
        var signature: PinDisplaySignature? = nil
    }

    private func captureSnapshots(token: UUID) async {
        guard isCurrentSession(token) else { return }
        let target = request?.display
        let screens = NSScreen.screens.filter { target == nil || displayID(for: $0) == target }
        let captured: [FrozenDisplay]
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            var result: [FrozenDisplay] = []
            for screen in screens {
                guard isCurrentSession(token) else { return }
                guard let displayID = displayID(for: screen),
                      let signature = PinScreenCapture.signature(for: displayID), signature.frame == screen.frame,
                      let display = content.displays.first(where: { $0.displayID == displayID }),
                      let pixels = signature.captureDimensions(width: display.width, height: display.height) else {
                    captureFailed()
                    return
                }
                let ids = Set(pins.values.flatMap(\.captureWindowIDs))
                guard let filter = PinScreenCapture.excludingOwnWindows(display, content: content, pins: ids) else {
                    captureFailed()
                    return
                }
                let configuration = SCStreamConfiguration()
                configuration.width = pixels.width
                configuration.height = pixels.height
                configuration.showsCursor = false
                let image = try await SingleFrameCapture.captureImage(contentFilter: filter, configuration: configuration)
                guard isCurrentSession(token) else { return }
                guard image.width == pixels.width, image.height == pixels.height,
                      PinScreenCapture.signature(for: displayID) == signature else {
                    captureFailed()
                    return
                }
                result.append(FrozenDisplay(frame: screen.frame, scale: screen.backingScaleFactor,
                                            id: displayID, image: image, signature: signature))
            }
            captured = result
        } catch {
            NSLog("Finepin: failed to capture display snapshots: \(error)")
            if isCurrentSession(token) { captureFailed() }
            return
        }

        guard isCurrentSession(token), !captured.isEmpty else {
            if isCurrentSession(token) { captureFailed() }
            return
        }

        showSnapshots(captured, token: token)
    }

    private func showSnapshots(_ captured: [FrozenDisplay], token: UUID) {
        guard isCurrentSession(token), let request else { return }
        defer { snapshotTask = nil }
        guard let target = request.display else {
            presentSelection(for: captured)
            return
        }
        guard let display = captured.first(where: { $0.id == target }) else {
            captureFailed()
            return
        }
        if request.destination == .editor {
            openDirectEditor(display.image, scale: display.scale, display: target, styles: request.styles)
        } else {
            presentSelection(for: [display], regionOnly: true)
            selectFullScreen(on: panels.first)
        }
    }

    /// A caller providing a bounded region can opt out of desktop window
    /// discovery, including the initial hover and closed-window refresh.
    func presentSelection(for captured: [FrozenDisplay], regionOnly: Bool = false) {
        guard editor == nil, panels.isEmpty, !captured.isEmpty else { return }
        if snapshotTask == nil { sessionMode = regionOnly ? .still : pinPreferences.mode }
        let token = sessionToken
        snapshots = Dictionary(uniqueKeysWithValues: captured.map { ($0.id, $0.image) })
        displaySignatures = Dictionary(uniqueKeysWithValues: captured.compactMap { display in
            display.signature.map { (display.id, $0) }
        })
        displaySnapshots = Dictionary(uniqueKeysWithValues: captured.map {
            ($0.id, DisplaySnapshot(identifier: "display-\($0.id)",
                                    pixelWidth: $0.image.width,
                                    pixelHeight: $0.image.height,
                                    scale: Double($0.scale)))
        })
        self.regionOnly = regionOnly
        if regionOnly {
            windowSelectionController = FinepinWindowSelectionController(targets: FinepinWindowTargets(frontToBack: []))
        } else {
            makeWindowSelectionController()
        }
        if let firstDisplay = captured.first.flatMap({ displaySnapshots[$0.id] }) {
            captureSession.begin(display: firstDisplay)
        }
        let styles = request?.styles ?? stylePreferences.snapshot()
        panels = captured.map { screen in
            let panel = SelectionOverlayPanel(frame: screen.frame)
            let view = SelectionOverlayView(image: screen.image,
                                            displayID: screen.id,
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
                                            onZoomIn: { [weak self] in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.magnifierAtPointer()?.changeMagnifierZoom(increasing: true)
                                            },
                                            onZoomOut: { [weak self] in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.magnifierAtPointer()?.changeMagnifierZoom(increasing: false)
                                            },
                                            onCopyColor: { [weak self] in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.copyMagnifierColor()
                                            },
                                            onOutput: { [weak self, weak panel] output in
                                                guard let self, self.isCurrentSession(token) else { return }
                                                self.performOutput(output, on: panel)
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
                                                guard self.windowFailureAlert == nil, self.savePanel == nil, !self.captureSession.canRetry else { return }
                                                if let pending = self.pendingLive {
                                                    self.pendingLive = nil
                                                    pending.stop()
                                                    for window in self.panels {
                                                        guard let overlay = window.contentView as? SelectionOverlayView else { continue }
                                                        overlay.waitingForPin = false
                                                        if overlay.showsRegionToolbar { window.makeFirstResponder(overlay.canvas ?? overlay) }
                                                    }
                                                } else {
                                                    self.cancelSession()
                                                }
                                            })
            if screen.signature != nil {
                view.onScroll = { [weak self, weak panel] in
                    guard let self, let panel, self.isCurrentSession(token) else { return }
                    self.startScroll(on: panel)
                }
            }
            view.initialStyles = styles
            view.pinMode = sessionMode
            view.onPin = { [weak self, weak panel] in
                guard let self, let panel, self.isCurrentSession(token) else { return }
                self.pinSelection(on: panel)
            }
            view.onAdjustSelection = { [weak self, weak panel] rect, update in
                guard let self, self.isCurrentSession(token) else { return }
                self.updateSelection(rect, on: panel, update: update)
            }
            view.pixelScale = screen.scale
            view.board = regionClipboard
            panel.contentView = view
            view.windowSelectionMode = windowSelectionController != nil
            panel.makeKeyAndOrderFront(nil)
            return panel
        }
        panels.forEach { $0.orderFrontRegardless() }
        guard !regionOnly else { return }
        let pointer = NSEvent.mouseLocation
        if let panel = panels.first(where: { $0.frame.contains(pointer) }) {
            moveWindowPointer(to: panel.convertPoint(fromScreen: pointer), on: panel)
        }
    }

    private func isCurrentSession(_ token: UUID) -> Bool {
        editor == nil && sessionActive && token == sessionToken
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
        guard windowFailureAlert == nil, scrolling == nil,
              !panels.contains(where: { ($0.contentView as? SelectionOverlayView)?.isSelectionSizeDisabled == true }) else {
            return false
        }
        switch captureSession.phase {
        case .saving, .failed: return false
        default: return pendingLive == nil && windowCaptureTask == nil && windowActions == nil && savePanel == nil
        }
    }

    private func updateSelection(_ rect: CGRect, on panel: SelectionOverlayPanel?,
                                 update: SelectionOverlayView.SelectionUpdate = .committed) {
        guard acceptsSelectionInput, let panel, let view = panel.contentView as? SelectionOverlayView else { return }
        // Intersecting an already-contained rect recomputes its width and
        // height from the edges and can lose exact whole points at 1.5x.
        let nextRect = view.bounds.contains(rect) ? rect : rect.standardized.intersection(view.bounds)
        guard nextRect.width > 0, nextRect.height > 0 else {
            clearSelection()
            return
        }
        let previousDisplay = selectedDisplay
        selectedDisplay = view.displayID
        guard let lastSelection = makeLastSelection(selection: nextRect, in: view.bounds),
              let pixels = pixelRect(for: nextRect, in: view.bounds),
              !view.adjustingSelection || view.canvas == nil || view.canvas?.document?.recrop(to: pixels) == true,
              captureSession.select(lastSelection, isPreview: update != .committed) else {
            selectedDisplay = previousDisplay
            return
        }
        selectedRect = nextRect
        panels.forEach {
            guard let otherView = $0.contentView as? SelectionOverlayView else { return }
            otherView.showsWaitingHint = false
            otherView.hoveredWindowRect = nil
            if $0 !== panel { otherView.selection = nil }
        }
        view.selection = selectedRect
        view.selectedPixels = update == .dragPreview ? nil : pixels
        view.showsRegionToolbar = update != .dragPreview
        hideAllMagnifiers()
        panel.orderFrontRegardless()
    }

    private func clearSelection() {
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
        guard refreshClosedWindows() else { return }
        windowSelectionController?.beginPointer(at: point, display: panel.frame,
                                                displayID: view.displayID,
                                                shiftHeld: shiftHeld && selectedRect == nil)
        updateWindowHighlights()
    }

    private func moveWindowPointer(to point: CGPoint, on panel: SelectionOverlayPanel?) {
        guard acceptsSelectionInput, let panel, let view = panel.contentView as? SelectionOverlayView else { return }
        if let rect = windowSelectionController?.movePointer(to: point, displayID: view.displayID) {
            updateSelection(rect, on: panel, update: .dragPreview)
            return
        }
        guard selectedRect == nil else { return }
        guard refreshClosedWindows() else { return }
        windowSelectionController?.updatePointer(at: point, display: panel.frame,
                                                displayID: view.displayID)
        updateWindowHighlights()
        refreshMagnifier(at: panel.convertPoint(toScreen: point))
    }

    private func endWindowPointer(at point: CGPoint, on panel: SelectionOverlayPanel?, shiftHeld: Bool) {
        guard acceptsSelectionInput, let panel, let view = panel.contentView as? SelectionOverlayView else { return }
        guard refreshClosedWindows() else { return }
        let confirmationDisplay = windowSelectionController?.selection.displayID
        let action = windowSelectionController?.endPointer(at: point, display: panel.frame,
                                                           displayID: view.displayID,
                                                           shiftHeld: shiftHeld) ?? .ignored
        handleWindowAction(action, on: panel, confirmationDisplay: confirmationDisplay)
        guard action != .selectionFailed else { return }
        updateWindowHighlights()
        if acceptsSelectionInput, selectedRect == nil {
            refreshMagnifier(at: panel.convertPoint(toScreen: point))
        }
    }

    private func windowShiftChanged(_ held: Bool) {
        guard sessionActive, acceptsSelectionInput, selectedRect == nil else { return }
        guard refreshClosedWindows() else { return }
        let confirmationDisplay = windowSelectionController?.selection.displayID
        if let action = windowSelectionController?.setShiftHeld(held) {
            handleWindowAction(action, confirmationDisplay: confirmationDisplay)
            guard action != .selectionFailed else { return }
            updateWindowHighlights()
            if !held { _ = magnifierAtPointer() }
        }
    }

    private func handleWindowAction(_ action: FinepinWindowSelectionController.Action,
                                    on panel: SelectionOverlayPanel? = nil,
                                    confirmationDisplay: CGDirectDisplayID? = nil) {
        switch action {
        case .ignored, .toggled:
            return
        case let .region(rect):
            guard let view = panel?.contentView as? SelectionOverlayView else { return }
            let image = CGSize(width: view.image.width, height: view.image.height)
            updateSelection(SelectionSize.aligned(rect, in: view.bounds, image: image), on: panel)
        case let .desktop(point):
            guard !regionOnly, selectedRect == nil, let panel, isExposedDesktopPoint(point, below: panel) else { return }
            selectFullScreen(on: panel)
        case let .confirmed(ids, displayID):
            guard acceptsSelectionInput, selectedRect == nil else { return }
            let token = sessionToken
            hideAllMagnifiers()
            windowCaptureTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let image = await self.captureWindowImage(ids: ids, token: token)
                guard !Task.isCancelled, self.isCurrentSession(token) else {
                    return
                }
                self.finishWindowCapture()
                guard let image else {
                    self.handleWindowCaptureFailure(on: displayID)
                    return
                }
                self.presentWindowPreview(image.image, outputScale: image.outputScale, on: displayID)
            }
            if let picker = panels.first(where: { ($0.contentView as? SelectionOverlayView)?.displayID == displayID }) {
                let progress = String(localized: "capture.window.inProgress")
                windowCaptureHelp = (picker, picker.accessibilityHelp(), progress)
                picker.setAccessibilityHelp(progress)
            }
        case .selectionFailed:
            let trigger = (panel?.contentView as? SelectionOverlayView)?.displayID
            handleWindowCaptureFailure(on: confirmationDisplay ?? trigger)
        }
    }

    func presentWindowPreview(_ image: CGImage, outputScale: CGFloat, on displayID: CGDirectDisplayID) {
        guard sessionActive, selectedRect == nil, editor == nil, acceptsSelectionInput else { return }
        guard let panel = panels.first(where: { ($0.contentView as? SelectionOverlayView)?.displayID == displayID }),
              let picker = panel.contentView as? SelectionOverlayView,
              outputScale.isFinite, outputScale > 0 else {
            handleWindowCaptureFailure(on: displayID)
            return
        }
        installWindowActions(image, outputScale: outputScale, styles: picker.currentStyles, on: panel)
    }

    private func installWindowActions(_ image: CGImage, outputScale: CGFloat, styles: ShapeMarkup,
                                      on panel: SelectionOverlayPanel) {
        // Retire the picker's callbacks, including those on other displays.
        sessionToken = UUID()
        let token = sessionToken
        var document = EditorDocument(crop: image, scale: outputScale)
        document.markup = styles
        let actions = WindowActionsView(document: document, clipboard: regionClipboard,
                                        onOutput: { [weak self, weak panel] output in
                                            guard let self, self.isCurrentSession(token) else { return }
                                            self.performOutput(output, on: panel)
                                        }, onCancel: { [weak self] in
                                            guard let self, self.isCurrentSession(token), self.savePanel == nil else { return }
                                            self.cancelSession()
                                        })
        for other in panels where other !== panel { other.orderOut(nil) }
        panels = [panel]
        snapshots.removeAll()
        windowEntries.removeAll()
        windowSelectionController = nil
        panel.contentView = actions
        if panel.isVisible { panel.makeKey() }
        panel.makeFirstResponder(actions.canvas)
    }

    private func captureWindowImage(ids: Set<UInt32>, token: UUID) async -> WindowBitmap? {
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
        var budget = WindowRasterBudget()
        var windows: [FinepinWindowCaptureWindow] = []
        var images: [UInt32: CGImage] = [:]
        do {
            // The picker freezes front-to-back order and the content origins.
            // Measure native framing before computing the union and placements.
            for entry in selectedEntries.reversed() {
                guard isCurrentSession(token), !Task.isCancelled,
                      let window = contentWindows[entry.id] else { return nil }
                let frame = appKitBounds(fromQuartzBounds: window.frame, spaces: spaces)
                let center = CGPoint(x: frame.midX, y: frame.midY)
                guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) })
                        ?? NSScreen.screens.first(where: { $0.frame.intersects(frame) }),
                      let displayID = displayID(for: screen) else { return nil }
                let filter = SCContentFilter(desktopIndependentWindow: window)
                let scale: CGFloat
                if #available(macOS 14, *) {
                    scale = CGFloat(filter.pointPixelScale)
                } else {
                    scale = screen.backingScaleFactor
                }
                guard scale.isFinite, scale > 0,
                      let width = Int(exactly: ceil(frame.width * scale)),
                      let height = Int(exactly: ceil(frame.height * scale)) else { return nil }
                let size = try FinepinPixelSize(width: width, height: height)
                @MainActor func captureFramed(_ available: WindowRasterBudget?) async throws -> NativeWindowCapture.Layer {
                    guard self.isCurrentSession(token), !Task.isCancelled else { throw CancellationError() }
                    if #available(macOS 14, *) {
                        return try await NativeWindowCapture.capture(size: size, scale: scale, budget: available) { config in
                            guard self.isCurrentSession(token), !Task.isCancelled else { throw CancellationError() }
                            return try await SingleFrameCapture.streamSample(contentFilter: filter, configuration: config)
                        }
                    }
                    if var preflight = available { try preflight.reserve(size) }
                    let image = try SingleFrameCapture.legacyWindow(window.windowID, framed: true)
                    guard image.width >= width, image.height >= height,
                          FinepinPixelSize.fits(width: image.width, height: image.height) else {
                        throw FinepinWindowCapturePlan.Error.invalidPixelSize
                    }
                    return try NativeWindowCapture.Layer(image, budget: available)
                }
                if ids.count == 1 {
                    let image = try await captureFramed(nil).image
                    guard isCurrentSession(token), !Task.isCancelled,
                          let canvas = FinepinWindowCapturePlan.makeCanvas(width: image.width, height: image.height) else {
                        return nil
                    }
                    canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                    guard let result = canvas.makeImage() else { return nil }
                    return WindowBitmap(image: result, outputScale: scale)
                }
                let (layer, insets) = try await NativeWindowCapture.groupLayer(size: size, scale: scale, budget: budget) {
                    guard self.isCurrentSession(token), !Task.isCancelled else { throw CancellationError() }
                    if #available(macOS 14, *) {
                        let plain = NativeWindowCapture.configuration(for: size)
                        plain.width = width
                        plain.height = height
                        plain.ignoreShadowsSingleWindow = true
                        let sample = try await SingleFrameCapture.streamSample(contentFilter: filter, configuration: plain)
                        guard let geometry = sample.geometry, geometry.scaleFactor == scale, geometry.contentScale == 1,
                              geometry.contentRect == CGRect(origin: .zero, size: frame.size) else {
                            throw FinepinWindowCapturePlan.Error.invalidRenderedBounds
                        }
                        return sample.image
                    } else {
                        return try SingleFrameCapture.legacyWindow(window.windowID, framed: false)
                    }
                } framed: { available in
                    try await captureFramed(available)
                }
                try budget.reserve(rowBytes: layer.backingBytes, rows: 1)
                guard isCurrentSession(token), !Task.isCancelled else { return nil }
                let contentFrame = CGRect(origin: entry.bounds.origin, size: frame.size)
                windows.append(try FinepinWindowCaptureWindow(
                    id: entry.id, contentFrame: contentFrame, shadowInsets: insets,
                    screenIdentifier: "display-\(displayID)", backingScale: scale, shadowSource: .nativeCapture))
                images[entry.id] = layer.image
            }
            let plan = try FinepinWindowCapturePlan(windowsBackToFront: windows, selectedIDs: ids,
                                                    availableWindowIDs: Set(contentWindows.keys))
            try budget.reserve(plan.canvasPixelSize)
            guard let image = plan.compose(images) else { return nil }
            return WindowBitmap(image: image, outputScale: plan.outputScale)
        } catch {
            if !Task.isCancelled { NSLog("Finepin: failed to capture window selection: \(error)") }
            return nil
        }
    }

    private func clearWindowSelectionState() {
        for panel in panels {
            guard let view = panel.contentView as? SelectionOverlayView else { continue }
            view.windowSelectionMode = windowSelectionController != nil
            view.selectedWindowRects = []
            view.hoveredWindowRect = nil
            view.updateWaitingState(hasSelection: false, selectingMultiple: false)
        }
    }

    // Key events can go to a different display than the pointer. Refresh
    // all overlays even when Shift was released without a mouse move.
    private func magnifierAtPointer() -> SelectionOverlayView? {
        guard acceptsSelectionInput, selectedRect == nil else { return nil }
        return refreshMagnifier(at: NSEvent.mouseLocation)
    }

    @discardableResult
    private func refreshMagnifier(at pointer: CGPoint) -> SelectionOverlayView? {
        SelectionOverlayView.refreshMagnifier(in: panels.compactMap { panel in
            guard let view = panel.contentView as? SelectionOverlayView else { return nil }
            return (view, panel.convertPoint(fromScreen: pointer))
        })
    }

    private func hideAllMagnifiers() {
        for panel in panels {
            (panel.contentView as? SelectionOverlayView)?.setMagnifierVisible(false)
        }
    }

    private func copyMagnifierColor() {
        guard let view = magnifierAtPointer(),
              view.copyMagnifierColor(to: regionClipboard) else { return }
        cancelSession()
    }

    private func updateWindowHighlights() {
        guard acceptsSelectionInput, selectedRect == nil, let controller = windowSelectionController else { return }
        let selectedIDs = controller.selectedWindowIDs
        for panel in panels {
            guard let view = panel.contentView as? SelectionOverlayView else { continue }
            view.windowSelectionMode = true
            let highlights = controller.highlights(on: panel.frame, displayID: view.displayID)
            view.selectedWindowRects = highlights.selected
            view.hoveredWindowRect = highlights.hovered
            view.updateWaitingState(hasSelection: !selectedIDs.isEmpty, selectingMultiple: controller.isSelectingMultiple)
        }
    }

    // The event that opened the sheet must not also start a new selection.
    private func refreshClosedWindows() -> Bool {
        guard !regionOnly, let controller = windowSelectionController else { return true }
        // A failed enumeration says nothing about which frozen targets have closed.
        guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
                as? [[String: Any]] else { return true }
        let liveIDs = Set(windows.compactMap { $0[kCGWindowNumber as String] as? UInt32 })
        var closedSelected = false
        var updated = controller
        for entry in windowEntries where !liveIDs.contains(entry.id) {
            closedSelected = closedSelected || updated.selectedWindowIDs.contains(entry.id)
            updated.exclude(entry.id)
        }
        windowSelectionController = updated
        if closedSelected, let action = windowSelectionController?.releaseShift() {
            handleWindowAction(action, confirmationDisplay: controller.selection.displayID)
            guard action != .selectionFailed else { return false }
            updateWindowHighlights()
        }
        return true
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
              let candidate = captureSession.restoreCandidate(for: display) else { return }
        let pixels = CGRect(x: candidate.x, y: candidate.y, width: candidate.width, height: candidate.height)
        let image = CGSize(width: display.pixelWidth, height: display.pixelHeight)
        updateSelection(SelectionSize.restored(from: pixels, in: view.bounds, image: image), on: panel)
    }

    private func performOutput(_ output: ShotToolbarOutput, on panel: SelectionOverlayPanel?,
                               retrying: Bool = false) {
        guard scrolling == nil, pendingLive == nil, savePanel == nil, windowCaptureTask == nil, let panel else { return }
        let png: Data?
        if let actions = windowActions {
            guard actions === panel.contentView, !copyingWindow, !actions.canvas.drawing else { return }
            if output == .editor {
                openEditor(on: panel)
                return
            }
            png = actions.canvas.document?.outputPNG()
        } else {
            guard let view = panel.contentView as? SelectionOverlayView,
                  view.showsRegionToolbar, !view.adjustingSelection, view.canvas?.drawing != true,
                  selectedDisplay == view.displayID, let selection = selectedRect else { return }
            if output == .editor {
                guard case .selected = captureSession.phase else { return }
                openEditor(on: panel)
                return
            }
            guard retrying ? captureSession.retrySaving() : captureSession.beginSaving() else { return }
            if let canvas = view.canvas {
                png = canvas.document?.outputPNG()
            } else {
                png = pixelRect(for: selection, in: view.bounds).flatMap { view.image.cropping(to: $0)?.screenshotPNG() }
            }
        }
        guard let png else {
            presentOutputFailure(output, on: panel)
            return
        }
        switch output {
        case .save:
            do {
                try ScreenshotFile.saveNewPNG(png, in: outputDirectory)
                finishOutput(.pngSaved)
            } catch {
                presentOutputFailure(.save, on: panel)
            }
        case .saveAs:
            presentSavePanel(for: png, on: panel)
        case .copy:
            if windowActions != nil {
                let token = sessionToken
                copyingWindow = true
                let result = CapturePasteboard(board: regionClipboard).replace(with: png) { isCurrentSession(token) }
                copyingWindow = false
                guard isCurrentSession(token) else { return }
                guard result == .delivered else {
                    presentOutputFailure(.copy, on: panel, restoreFailed: result == .restoreFailed)
                    return
                }
            } else {
                regionClipboard.clearContents()
                guard regionClipboard.setData(png, forType: .png) else {
                    presentOutputFailure(.copy, on: panel)
                    return
                }
            }
            finishOutput(.copiedToClipboard)
        case .editor:
            assertionFailure("The editor takes the frozen crop before PNG encoding")
        }
    }

    private func finishOutput(_ output: RegionCaptureOutput) {
        guard windowActions != nil || captureSession.succeed(output) else { return }
        endSession()
    }

    private func presentSavePanel(for png: Data, on overlay: SelectionOverlayPanel) {
        let panel = NSSavePanel()
        savePanel = panel
        let token = sessionToken
        panel.title = String(localized: "capture.save.title")
        panel.nameFieldStringValue = ScreenshotFile.filename()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        panel.beginSheetModal(for: overlay) { [weak self, weak overlay, weak panel] response in
            guard let self, let overlay, let panel,
                  self.isCurrentSession(token), self.savePanel === panel else { return }
            self.savePanel = nil
            guard response == .OK, let destination = panel.url else {
                self.captureSession.cancelSaving()
                overlay.makeKey()
                let canvas = self.windowActions?.canvas ?? (overlay.contentView as? SelectionOverlayView)?.canvas
                overlay.makeFirstResponder(canvas?.inputTarget ?? overlay.contentView)
                return
            }
            do {
                try png.write(to: destination, options: .atomic)
                self.finishOutput(.pngSaved)
            } catch {
                self.presentOutputFailure(.saveAs, on: overlay)
            }
        }
    }

    private func presentOutputFailure(_ output: ShotToolbarOutput, on panel: SelectionOverlayPanel,
                                      restoreFailed: Bool = false) {
        guard windowActions != nil || captureSession.failSaving() else { return }
        let alert = NSAlert()
        let copy = output == .copy
        alert.messageText = copy ? String(localized: "capture.copy.failure.title")
            : String(localized: "capture.save.failure.title")
        if restoreFailed {
            alert.informativeText = String(localized: "scroll.restoreFailed", table: "ScrollCapture")
        } else if windowActions != nil {
            alert.informativeText = String(localized: "editor.output.failure")
        } else {
            alert.informativeText = copy ? String(localized: "capture.copy.failure.message")
                : String(localized: "capture.save.failure.message")
        }
        alert.addButton(withTitle: copy ? String(localized: "capture.copy.failure.retry")
            : String(localized: "toolbar.saveAs"))
        let cancel = windowActions == nil ? String(localized: "capture.permission.cancel") : String(localized: "editor.continue")
        alert.addButton(withTitle: cancel).keyEquivalent = "\u{1b}"
        let token = sessionToken
        alert.beginSheetModal(for: panel) { [weak self, weak panel] response in
            guard let self, let panel, self.isCurrentSession(token) else { return }
            if response == .alertFirstButtonReturn {
                self.performOutput(copy ? .copy : .saveAs, on: panel, retrying: true)
            } else if let actions = self.windowActions {
                panel.makeFirstResponder(actions.canvas.inputTarget)
            } else {
                self.cancelSession()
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
        return SelectionSize.pixels(for: selection, in: bounds, image: CGSize(width: image.width, height: image.height))
    }

    private func cancelSession() {
        savePanel?.orderOut(nil)
        savePanel = nil
        captureSession.cancel()
        endSession()
    }

    private func openEditor(on panel: SelectionOverlayPanel, longImage: CGImage? = nil) {
        guard editor == nil else { return }
        let view = panel.contentView as? SelectionOverlayView
        let source: EditorSource
        do {
            if let actions = windowActions {
                source = try actions.editorSource(sessionID: sessionToken)
            } else if let view, let longImage {
                source = try EditorSource(sessionID: sessionToken, image: longImage, markup: view.currentStyles,
                                          scale: view.pixelScale)
            } else if let view, let selection = selectedRect, let rect = pixelRect(for: selection, in: view.bounds) {
                source = try EditorSource(sessionID: sessionToken, image: view.image, selection: rect,
                                          markup: view.canvas?.document?.markup ?? view.initialStyles,
                                          scale: view.pixelScale, draft: view.canvas?.pendingText,
                                          mosaic: view.canvas?.document?.mosaic)
            } else {
                throw AnnotationHandoff.ValidationError.invalidSelection
            }
        } catch {
            if let scrolling { scrolling.outputFailed() } else { showEditorFailure(on: panel) }
            return
        }

        presentEditor(source, on: panel, screen: panel.screen, longImage: longImage != nil)
    }

    private func openDirectEditor(_ image: CGImage, scale: CGFloat, display: CGDirectDisplayID, styles: ShapeMarkup) {
        do {
            let source = try EditorSource(sessionID: sessionToken, image: image, markup: styles, scale: scale)
            let screen = NSScreen.screens.first { displayID(for: $0) == display }
            presentEditor(source, on: nil, screen: screen, longImage: false)
        } catch {
            captureFailed()
        }
    }

    private func presentEditor(_ source: EditorSource, on panel: SelectionOverlayPanel?, screen: NSScreen?, longImage: Bool) {
        let view = panel?.contentView as? SelectionOverlayView
        let candidate = ScreenshotEditor(source: source, directory: outputDirectory,
                                         clipboard: regionClipboard, screen: screen, longImage: longImage)
        editor = candidate
        candidate.onClose = { [weak self, weak candidate] in
            guard let self, let candidate, self.editor === candidate else { return }
            self.editor = nil
            self.cancelSession()
        }
        // Focus now belongs to the editor handoff. Its failure path restores
        // the locked preview and allows delivery of the same image again.
        view?.scrollCapture = nil
        panels.forEach { $0.orderOut(nil) }
        candidate.bringForward()

        // Activation can complete on a later run-loop turn for a menu-bar app.
        // Keep the original selection alive until the canvas actually has focus.
        Task { @MainActor [weak self, weak candidate] in
            guard let self, let candidate else { return }
            for _ in 0..<75 {
                guard self.editor === candidate else { return }
                if candidate.focused { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard self.editor === candidate, self.sessionToken == source.sessionID else { return }
            do {
                try candidate.accept(sourceDismissed: self.panels.allSatisfy { !$0.isVisible })
            } catch {
                NSLog("Finepin: editor handoff failed, restoring selection: \(error) \(candidate.focusState)")
                candidate.discard()
                self.editor = nil
                guard let panel else {
                    self.captureFailed()
                    return
                }
                self.panels.forEach { $0.orderFrontRegardless() }
                panel.makeKey()
                if let scrolling = self.scrolling, let view {
                    view.scrollCapture = scrolling
                    panel.makeFirstResponder(view)
                    scrolling.outputFailed()
                } else {
                    panel.makeFirstResponder(self.windowActions?.canvas.inputTarget ?? view?.canvas?.inputTarget ?? view)
                    self.showEditorFailure(on: panel)
                }
                return
            }
            let settings = self.originSettings
            let originalApplication = self.clearSessionState()
            candidate.onClose = { [weak self, weak candidate] in
                guard let self, let candidate, self.editor === candidate else { return }
                self.editor = nil
                originalApplication?.activate()
                settings?.orderFront(nil)
                settings?.makeKey()
            }
        }
    }

    private func showEditorFailure(on panel: SelectionOverlayPanel) {
        let alert = NSAlert()
        alert.messageText = String(localized: "editor.open.failure")
        alert.addButton(withTitle: String(localized: "capture.window.failure.dismiss"))
        alert.beginSheetModal(for: panel)
    }

    private func finishWindowCapture() {
        windowCaptureTask = nil
        guard let help = windowCaptureHelp else { return }
        windowCaptureHelp = nil
        if help.panel.accessibilityHelp() == help.temporary {
            help.panel.setAccessibilityHelp(help.previous)
        }
    }

    private func handleWindowCaptureFailure(on displayID: CGDirectDisplayID?) {
        guard windowFailureAlert == nil, sessionActive, selectedRect == nil, editor == nil else { return }
        windowCaptureTask?.cancel()
        finishWindowCapture()
        clearWindowSelectionState()
        hideAllMagnifiers()

        let available = panels.filter { $0.isVisible && $0.attachedSheet == nil && $0.contentView is SelectionOverlayView }
        let preferred = available.first { ($0.contentView as? SelectionOverlayView)?.displayID == displayID }
        guard let picker = preferred ?? available.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? available.first else { return }

        let token = sessionToken
        let alert = NSAlert()
        alert.messageText = String(localized: "capture.window.failure.title")
        alert.informativeText = String(localized: "capture.window.failure.message")
        alert.addButton(withTitle: String(localized: "capture.window.failure.dismiss"))
        windowFailureAlert = alert
        panels.forEach { $0.blocksSelection = $0 !== picker }
        alert.beginSheetModal(for: picker) { [weak self, weak alert] _ in
            // Let AppKit finish detaching the sheet before restoring the key panel.
            DispatchQueue.main.async { [weak self, weak alert] in
                guard let self, let alert, self.isCurrentSession(token), self.windowFailureAlert === alert else { return }
                self.windowFailureAlert = nil
                self.panels.forEach { $0.blocksSelection = false }
                self.restoreWindowPicker(token: token)
            }
        }
    }

    private func restoreWindowPicker(token: UUID) {
        guard acceptsSelectionInput, selectedRect == nil else { return }
        let pointer = NSEvent.mouseLocation
        guard let panel = panels.first(where: { $0.isVisible && $0.frame.contains(pointer) }),
              panel.attachedSheet == nil, let view = panel.contentView as? SelectionOverlayView else { return }
        panel.makeKey()
        guard isCurrentSession(token), panel.isKeyWindow, panel.makeFirstResponder(view),
              isCurrentSession(token), panel.isVisible, panel.firstResponder === view else { return }
        moveWindowPointer(to: panel.convertPoint(fromScreen: pointer), on: panel)
    }

    private func endSession() {
        let settings = originSettings
        let application = clearSessionState()
        application?.activate()
        settings?.orderFront(nil)
        settings?.makeKey()
    }

    private func clearSessionState() -> NSRunningApplication? {
        sessionToken = UUID()
        if let alert = windowFailureAlert {
            windowFailureAlert = nil
            let sheet = alert.window
            panels.first(where: { $0.attachedSheet === sheet })?.endSheet(sheet, returnCode: .cancel)
        }
        request = nil
        originSettings = nil
        picker.cancel()
        scrolling?.stop()
        scrolling = nil
        regionOnly = false
        pendingLive?.stop()
        pendingLive = nil
        snapshotTask?.cancel()
        snapshotTask = nil
        windowCaptureTask?.cancel()
        finishWindowCapture()
        savePanel?.orderOut(nil)
        savePanel = nil
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        snapshots.removeAll()
        displaySnapshots.removeAll()
        displaySignatures.removeAll()
        windowEntries.removeAll()
        windowSelectionController = nil
        selectedDisplay = nil
        selectedRect = nil
        captureSession.cancel()
        captureSession.reset()
        let application = originApplication
        originApplication = nil
        return application
    }

    func cleanupForTermination() {
        openingPin = nil
        for pin in Array(pins.values) { pin.close() }
        editor?.discard()
        editor = nil
        _ = clearSessionState()
    }
}

@MainActor
private struct CapturePasteboard: ScrollPNGDestination {
    let board: NSPasteboard

    var changeCount: Int { board.changeCount }

    func prepare(_ png: Data) -> NSPasteboardItem? {
        let item = NSPasteboardItem()
        return item.setData(png, forType: .png) ? item : nil
    }

    func snapshot() -> [NSPasteboardItem]? {
        guard let items = board.pasteboardItems else { return nil }
        var saved: [NSPasteboardItem] = []
        for item in items {
            let types = item.types
            guard !types.isEmpty else { return nil }
            let copy = NSPasteboardItem()
            for type in types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else { return nil }
            }
            saved.append(copy)
        }
        return saved
    }

    func claim() -> Int { board.clearContents() }
    func write(_ items: [NSPasteboardItem]) -> Bool { board.writeObjects(items) }
}

extension RegionCaptureController {
    private func startScroll(on panel: SelectionOverlayPanel) {
        guard acceptsSelectionInput, case .selected = captureSession.phase,
              let view = panel.contentView as? SelectionOverlayView, selectedDisplay == view.displayID,
              let rect = selectedRect, rect == view.selection, pixelRect(for: rect, in: view.bounds) == view.selectedPixels
        else { return }
        let token = sessionToken
        let capture = ScrollRegionCapture(view: view, signature: displaySignatures[view.displayID],
                                          environment: scrollEnvironment, directory: outputDirectory) {
            [weak self, weak panel] capture, event in
            guard let self, let panel, self.isCurrentSession(token), self.scrolling === capture else { return }
            switch event {
            case .restore:
                self.scrolling = nil
                self.panels.forEach { $0.blocksSelection = false }
            case .cancel:
                self.cancelSession()
            case .focusLost:
                // Leave focus with the application the user switched to.
                _ = self.clearSessionState()
            case .editor(let image):
                self.openEditor(on: panel, longImage: image)
            case .copy(let png):
                let board = CapturePasteboard(board: self.regionClipboard)
                let copied = capture.copy(png, to: board) {
                    self.isCurrentSession(token) && self.scrolling === capture
                }
                if copied { self.finishScrollOutput(.copiedToClipboard) }
            case .saved:
                self.finishScrollOutput(.pngSaved)
            }
        }
        guard let capture else { return }
        scrolling = capture
        panels.forEach { $0.blocksSelection = $0 !== panel }
        panel.makeKey()
        capture.start()
    }

    private func finishScrollOutput(_ output: RegionCaptureOutput) {
        guard captureSession.beginSaving() else { return }
        finishOutput(output)
    }
}

extension RegionCaptureController {
    private func pinSelection(on panel: SelectionOverlayPanel) {
        guard case .selected = captureSession.phase, acceptsSelectionInput,
              let view = panel.contentView as? SelectionOverlayView, selectedDisplay == view.displayID,
              view.showsRegionToolbar, !view.adjustingSelection, panel.attachedSheet == nil,
              view.canvas?.drawing != true, view.canvas?.textInput == nil,
              let area = selectedRect, let pixels = view.selectedPixels,
              let screen = NSScreen.screens.first(where: { displayID(for: $0) == view.displayID }) else { return }

        let document: EditorDocument
        if let canvas = view.canvas {
            guard let current = canvas.document, current.offset == pixels.origin,
                  current.size == pixels.size else { return }
            document = current
        } else {
            guard let crop = view.image.cropping(to: pixels) else { return }
            var fresh = EditorDocument(crop: crop, scale: view.pixelScale,
                                       mosaic: MosaicSource(image: view.image), offset: pixels.origin)
            fresh.markup = view.initialStyles
            document = fresh
        }
        let placement = PinPlacement(selection: panel.convertToScreen(area), visible: screen.visibleFrame)
        guard let source = PinSource(displayID: view.displayID, displaySize: view.bounds.size,
                                     imageSize: CGSize(width: view.image.width, height: view.image.height),
                                     selection: pixels, signature: displaySignatures[view.displayID]) else { return }
        if sessionMode == .live {
            beginLivePin(source: source, document: document, placement: placement, panel: panel)
            return
        }
        guard let frame = PinFrame(document), showPin(frame, placement: placement, screen: screen, source: source) else {
            let alert = NSAlert()
            alert.messageText = String(localized: "pin.failure")
            alert.beginSheetModal(for: panel)
            return
        }
        endSession()
    }

    private func beginLivePin(source: PinSource, document: EditorDocument, placement: PinPlacement,
                              panel: SelectionOverlayPanel) {
        let token = sessionToken
        let session = LivePinSession(source: source, markup: document.markup.redactionsOnly(),
                                     scale: document.scale, stream: makeStream(source))
        pendingLive = session
        for overlay in panels { (overlay.contentView as? SelectionOverlayView)?.waitingForPin = true }
        session.onFailure = { [weak self, weak panel] feed in
            guard let self, let panel, self.pendingLive === feed, self.isCurrentSession(token) else { return }
            self.pendingLive = nil
            for overlay in self.panels { (overlay.contentView as? SelectionOverlayView)?.waitingForPin = false }
            let alert = NSAlert()
            alert.messageText = String(localized: "pin.live.failure")
            alert.beginSheetModal(for: panel) { [weak panel] _ in
                guard let panel, let view = panel.contentView as? SelectionOverlayView else { return }
                panel.makeFirstResponder(view.canvas ?? view)
            }
        }
        session.onFrame = { [weak self] feed, frame in
            guard let self, self.pendingLive === feed, self.isCurrentSession(token) else { feed.stop(); return }
            guard let screen = NSScreen.screens.first(where: { self.displayID(for: $0) == source.displayID }),
                  self.showPin(frame, placement: placement, screen: screen, source: source, session: feed)
            else {
                let fail = feed.onFailure
                feed.stop()
                fail?(feed)
                return
            }
            self.pendingLive = nil
            self.endSession()
        }
        session.start()
    }

    private func showPin(_ frame: PinFrame, placement: PinPlacement, screen: NSScreen,
                         source: PinSource, session: LivePinSession? = nil) -> Bool {
        let pin = PinWindow(frame: frame, placement: placement, screen: screen, source: source)
        pin.onStartLive = { [weak self] pin in
            guard let self, self.pins[ObjectIdentifier(pin)] === pin else { return }
            let live = LivePinSession(source: source, markup: pin.document.markup, scale: pin.document.scale,
                                      stream: self.makeStream(source))
            pin.attach(live)
            live.start()
        }
        pin.onEdit = { [weak self] in self?.editPin($0) }
        pin.onDismiss = { [weak self] window in
            guard let self else { return }
            self.pins.removeValue(forKey: ObjectIdentifier(window))
            if self.openingPin === window {
                self.openingPin = nil
                self.editor?.discard()
                self.editor = nil
            }
        }
        pins[ObjectIdentifier(pin)] = pin
        guard pin.present() else {
            pin.close()
            return false
        }
        if let session { pin.attach(session) }
        return true
    }

    private func editPin(_ pin: PinWindow) {
        guard pins[ObjectIdentifier(pin)] === pin, pin.isVisible, !pin.editing, !sessionActive else { return }
        if let editor {
            editor.bringForward()
            return
        }
        guard let pinSource = pin.source else { return }
        let document = pin.document
        let placement = pin.placement
        guard let source = try? EditorSource(sessionID: UUID(), image: document.mosaic.image,
                                             selection: CGRect(origin: document.offset, size: document.size),
                                             markup: document.markup, scale: document.scale, mosaic: document.mosaic,
                                             surface: .pin)
        else { NSSound.beep(); return }
        let display = pin.screen.flatMap(displayID(for:))
        let candidate = ScreenshotEditor(source: source, directory: outputDirectory,
                                         clipboard: regionClipboard, screen: pin.screen) { [weak self] updated in
            guard let self, self.editor != nil, self.openingPin == nil,
                  let screen = NSScreen.screens.first(where: { self.displayID(for: $0) == display }) ?? NSScreen.main
            else { return false }
            var restored = placement
            if !screen.visibleFrame.contains(restored.frame) { restored.fit(in: screen.visibleFrame) }
            guard let frame = PinFrame(updated) else { return false }
            return self.showPin(frame, placement: restored, screen: screen, source: pinSource)
        }
        openingPin = pin
        pin.beginEditing()
        editor = candidate
        candidate.onClose = { [weak self, weak candidate] in
            guard let self, let candidate, self.editor === candidate else { return }
            self.openingPin?.restore()
            self.openingPin = nil
            self.editor = nil
        }
        candidate.bringForward()
        Task { @MainActor [weak self, weak candidate, weak pin] in
            guard let self, let candidate, let pin else { return }
            for _ in 0..<75 {
                guard self.editor === candidate, self.openingPin === pin else { return }
                if candidate.focused { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard self.editor === candidate, self.openingPin === pin else { return }
            do {
                guard candidate.focused else { throw AnnotationHandoff.ValidationError.destinationNotFocused }
                pin.orderOut(nil)
                try candidate.accept(sourceDismissed: !pin.isVisible)
                self.openingPin = nil
                pin.close()
            } catch {
                NSLog("Finepin: could not unpin screenshot: \(error)")
                self.openingPin = nil
                self.editor = nil
                candidate.discard()
                pin.restore()
                NSSound.beep()
            }
        }
    }
}
