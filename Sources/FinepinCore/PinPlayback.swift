/// The window may only present a committed frame. The editor sees exactly
/// that frame, even if a newer one arrives during the focus transition.
@MainActor
final class PinPlayback {
    private(set) var current: PinFrame
    private(set) var mode: PinMode = .still
    private(set) var editing = false
    private var session: LivePinSession?
    private var deferredFrame: PinFrame?
    var waiting: Bool { session != nil && mode == .still }
    var onDisplay: ((PinFrame) -> Void)?
    var onFailure: (() -> Void)?

    init(frame: PinFrame) { current = frame }

    func attach(_ live: LivePinSession) {
        guard session == nil, !editing else { live.stop(); return }
        session = live
        if live.receivedFrame { mode = .live }
        live.onFrame = { [weak self] feed, frame in
            guard let self, self.session === feed else { return }
            if self.editing {
                self.deferredFrame = frame
            } else {
                self.display(frame)
            }
        }
        live.onFailure = { [weak self] feed in
            guard let self, self.session === feed else { return }
            self.freeze()
            self.onFailure?()
        }
    }

    private func display(_ frame: PinFrame) {
        mode = .live
        current = frame
        onDisplay?(frame)
    }

    func beginEditing() {
        if waiting { freeze() }
        editing = true
    }

    func resume() {
        editing = false
        if let deferredFrame {
            display(deferredFrame)
            self.deferredFrame = nil
        }
    }

    func freeze() {
        session?.stop()
        session = nil
        deferredFrame = nil
        mode = .still
    }
}
