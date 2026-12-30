import AppKit
import ApplicationServices

/// The same locked source is supplied to both adapters, including when a
/// caller supplies its own frame provider and a restricted input target.
@MainActor
struct ScrollRegionEnvironment {
    typealias Encode = @MainActor (CGImage, URL?) async -> ScrollRegionPNG?
    var hasAccess: () -> Bool = { AXIsProcessTrusted() }
    var mode: () -> ScrollMode = { ScrollPreferences().mode }
    var makeSession: (PinSource, ScrollMode) -> ScrollCaptureSession? = { source, mode in
        guard let wheel = ScrollWheel(source: source) else { return nil }
        return ScrollCaptureSession(source: source, mode: mode, stream: ScrollStream(source: source), wheel: wheel)
    }
    var encode: Encode = { await ScrollRegionPNG.encode($0, savingIn: $1) }
}

@MainActor
final class ScrollRegionCapture: NSObject {
    enum Event {
        case restore, cancel, focusLost
        case editor(CGImage)
        case copy(Data)
        case saved
    }

    private weak var view: SelectionOverlayView?
    private let session: ScrollCaptureSession
    private let directory: URL
    private let encode: ScrollRegionEnvironment.Encode
    private let notify: (ScrollRegionCapture, Event) -> Void
    private var closed = false
    private var noticeTimer: Task<Void, Never>?
    private var encoding: Task<Void, Never>?
    private var thumbnail: CGImage?
    private var result: CGImage?
    private var menu: NSMenu?
    private var menuChoice: ScrollMode?
    private var retry = false
    private var restoreFailed = false
    private var presentation = ScrollPreviewState.preparing
    private(set) lazy var preview = ScrollPreviewView { [weak self] in self?.perform($0) }

    init?(view: SelectionOverlayView, signature: PinDisplaySignature?, environment: ScrollRegionEnvironment,
          directory: URL, notify: @escaping (ScrollRegionCapture, Event) -> Void) {
        guard view.canStartScroll, let pixels = view.selectedPixels else { return nil }
        guard environment.hasAccess() else {
            view.showScrollMessage(String(localized: "scroll.permission", table: "ScrollCapture"))
            return nil
        }
        guard pixels.width >= 32, pixels.height >= 32 else {
            view.showScrollMessage(String(localized: "scroll.minimum", table: "ScrollCapture"))
            return nil
        }
        guard let signature,
              let source = PinSource(displayID: view.displayID, displaySize: view.bounds.size,
                                     imageSize: CGSize(width: view.image.width, height: view.image.height),
                                     selection: pixels, signature: signature),
              let session = environment.makeSession(source, environment.mode()), session.source == source else {
            view.showScrollMessage(String(localized: "scroll.startFailed", table: "ScrollCapture"))
            return nil
        }
        self.view = view
        self.session = session
        self.directory = directory
        self.encode = environment.encode
        self.notify = notify
    }

    func start() {
        guard !closed, let view, view.setSelectionSizeDisabled(true) else { restore(); return }
        view.scrollCapture = self
        view.showScrollMessage(nil)
        view.addSubview(preview)
        session.onEvent = { [weak self] _, event in self?.receive(event) }
        session.start()
    }

    private func receive(_ event: ScrollCaptureSession.Event) {
        guard !closed else { return }
        switch event {
        case let .output(action, image):
            result = image
            deliver(action)
        case let .changed(state, notice):
            if let image = session.preview { thumbnail = image }
            if !state.menuOpen { menu?.cancelTracking() }
            noticeTimer?.cancel()
            switch state.phase {
            case .preparing: presentation = .preparing
            case .capturing:
                if let notice {
                    presentation = notice == .stalled ? .stalled : .targetLeft
                    noticeTimer = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(3)) } catch { return }
                        guard let self else { return }
                        receive(.changed(session.state, nil))
                    }
                } else {
                    presentation = state.needsRollback ? .paused : (state.mode == .automatic ? .automatic : .manual)
                }
            case .stopped(.bottom): presentation = .bottom
            case .stopped(.interrupted): presentation = .interrupted
            case .stopped(.imageLimit): presentation = .imageLimit
            case .generating: presentation = .generating
            case .startFailed: restore(); return
            case .cancelled, .completed: return
            }
            view?.needsLayout = true
        }
    }

    func layout(selection: CGRect, visible: CGRect) {
        guard let view, !closed else { return }
        preview.frame = view.bounds
        let failure: String? = if !retry { nil }
            else if restoreFailed { String(localized: "scroll.restoreFailed", table: "ScrollCapture") }
            else if result == nil { String(localized: "scroll.renderFailed", table: "ScrollCapture") }
            else { String(localized: "scroll.outputFailed", table: "ScrollCapture") }
        // A target-loss notice can coincide with a required rollback. The
        // policy owns the controls even while a transient notice is visible.
        let state = session.state
        let controls = ShotToolbarState(canScroll: state.canToggle, canOutput: state.canOutput || (retry && result != nil))
        preview.update(state: presentation, acceptedImage: thumbnail, selection: selection, visibleBounds: visible,
                       noticeOverride: failure, toolbarState: controls)
    }

    private func restore() {
        stop()
        view?.setSelectionSizeDisabled(false)
        view?.showScrollMessage(String(localized: "scroll.startFailed", table: "ScrollCapture"))
        notify(self, .restore)
    }

    func stop() {
        guard !closed else { return }
        closed = true
        session.onEvent = nil
        session.cancel()
        noticeTimer?.cancel()
        encoding?.cancel()
        menu?.cancelTracking()
        result = nil
        thumbnail = nil
        view?.scrollCapture = nil
        preview.removeFromSuperview()
    }

    func cancel() {
        guard !closed else { return }
        stop()
        notify(self, .cancel)
    }

    func lostFocus() {
        // A native menu temporarily owns key events. Its Escape belongs to
        // AppKit, and closing it must not also cancel the capture.
        guard menu == nil, !closed else { return }
        stop()
        notify(self, .focusLost)
    }

    @discardableResult
    func keyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .command && (event.keyCode == 12 || event.charactersIgnoringModifiers?.lowercased() == "q") {
            return false
        }
        guard !closed, flags.isEmpty, !event.isARepeat else { return true }
        if let menu {
            if event.keyCode == 53 { menu.cancelTracking() }
            return true
        }
        switch event.keyCode {
        case 53: cancel()
        case 49: perform(.scroll)
        case 36, 76: perform(.output(.copy))
        default: break
        }
        return true
    }

    func wheel(_ event: NSEvent) {
        guard !closed, let input = ScrollWheel.manualInput(event) else { return }
        session.forwardManual(at: input.point, delta: input.delta)
    }

    func showMenu(at point: CGPoint) {
        guard let view, let menu = beginMenu(at: point) else { return }
        menu.popUp(positioning: nil, at: point, in: view)
        endMenu()
        if view.window?.isKeyWindow == false { lostFocus() }
    }

    func beginMenu(at point: CGPoint) -> NSMenu? {
        guard !closed, menu == nil, let view, let selection = view.selection,
              !preview.toolbar.frame.contains(point),
              session.openMenu(insideSelection: selection.contains(point)) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for mode in ScrollMode.allCases {
            let title = mode == .manual ? String(localized: "scroll.manualMode", table: "ScrollCapture")
                : String(localized: "scroll.automaticMode", table: "ScrollCapture")
            let item = menu.addItem(withTitle: title, action: #selector(chooseMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = session.state.mode == mode ? .on : .off
            item.isEnabled = session.canSelect(mode)
        }
        self.menu = menu
        return menu
    }

    @objc private func chooseMode(_ sender: NSMenuItem) {
        guard sender.menu === menu, let raw = sender.representedObject as? String,
              let mode = ScrollMode(rawValue: raw), session.canSelect(mode) else { return }
        menuChoice = mode
    }

    func endMenu() {
        menu = nil
        defer { menuChoice = nil }
        if !closed { session.closeMenu(selecting: menuChoice) }
    }

    private func perform(_ action: ShotToolbarAction) {
        guard !closed, menu == nil else { return }
        switch action {
        case .cancel: cancel()
        case .scroll: session.toggle()
        case .output(.editor): output(.editor)
        case .output(.save): output(.save)
        case .output(.copy): output(.copy)
        default: break
        }
    }

    private func output(_ action: ScrollPolicy.Output) {
        if retry, result != nil {
            retry = false
            restoreFailed = false
            presentation = .generating
            view?.needsLayout = true
            deliver(action)
        } else {
            session.output(action)
        }
    }

    private func deliver(_ action: ScrollPolicy.Output) {
        guard let result else { outputFailed(); return }
        if action == .editor { notify(self, .editor(result)); return }
        encoding = Task { [weak self, directory, encode] in
            let output = await encode(result, action == .save ? directory : nil)
            guard !Task.isCancelled, let self, !closed else { output?.discard(); return }
            encoding = nil
            switch output {
            case .copy(let data): notify(self, .copy(data))
            case .file(let temporary) where ScrollRegionPNG.publish(temporary, in: directory): notify(self, .saved)
            default:
                output?.discard()
                outputFailed()
            }
        }
    }

    func copy(_ png: Data, to destination: some ScrollPNGDestination, whileActive active: () -> Bool) -> Bool {
        let outcome = destination.replace(with: png) { !closed && active() }
        guard !closed, active() else { return false }
        if outcome == .delivered { return true }
        restoreFailed = outcome == .restoreFailed
        outputFailed()
        return false
    }

    func outputFailed() {
        guard !closed else { return }
        retry = true
        presentation = result == nil ? .generating : .interrupted
        view?.needsLayout = true
    }
}
