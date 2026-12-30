import AppKit

/// A passive overlay in unflipped host coordinates. Only the toolbar takes clicks.
@MainActor
final class ScrollPreviewView: NSView {
    let toolbar: ShotToolbar
    private(set) var image: CGImage?
    private(set) var previewFrame: CGRect = .zero
    var occupiedFrames: [CGRect] {
        [toolbar.frame, notice.frame, previewFrame].filter { !$0.isEmpty }
    }
    private let notice = NSView()
    private let label = NSTextField(wrappingLabelWithString: "")

    init(perform: @escaping (ShotToolbarAction) -> Void) {
        toolbar = ShotToolbar(contents: .scrollActions, perform: perform)
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        notice.wantsLayer = true
        notice.layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.96).cgColor
        notice.layer?.cornerRadius = 8
        label.setAccessibilityIdentifier("scroll.notice")
        notice.addSubview(label)
        addSubview(notice)
        addSubview(toolbar)
    }

    required init?(coder: NSCoder) { nil }

    /// Send only accepted images. Status-only updates retain the last one.
    /// Begin each session with .preparing to discard the previous thumbnail.
    func update(state: ScrollPreviewState, acceptedImage: CGImage? = nil,
                selection: CGRect, visibleBounds: CGRect, noticeOverride: String? = nil,
                toolbarState: ShotToolbarState? = nil) {
        if state == .preparing {
            image = nil
        } else if let acceptedImage {
            image = acceptedImage
        }

        let actions = toolbarState ?? state.toolbarState(hasImage: image != nil)
        toolbar.update(state: actions, scrollToolTip: actions.canScroll ? state.modeTip : nil)
        toolbar.frame = ShotToolbarLayout.frame(size: toolbar.preferredSize, beside: selection, in: visibleBounds)

        if let message = noticeOverride ?? state.notice {
            notice.isHidden = false
            label.stringValue = message
            let width = min(visibleBounds.width, ceil(label.attributedStringValue.size().width) + 24)
            label.preferredMaxLayoutWidth = max(1, width - 16)
            let height = ceil(label.intrinsicContentSize.height)
            label.frame = CGRect(x: 8, y: 5, width: label.preferredMaxLayoutWidth, height: height)
            let size = CGSize(width: width, height: height + 10)
            notice.frame = ScrollPreviewLayout.noticeFrame(size: size, beside: toolbar.frame, in: visibleBounds)
        } else {
            notice.isHidden = true
            notice.frame = .zero
        }

        let oldFrame = previewFrame
        if let image {
            previewFrame = ScrollPreviewLayout.frame(imageSize: CGSize(width: image.width, height: image.height),
                                                     beside: selection, in: visibleBounds,
                                                     avoiding: [toolbar.frame, notice.frame])
        } else {
            previewFrame = .zero
        }
        if acceptedImage != nil || oldFrame != previewFrame {
            setNeedsDisplay(oldFrame.insetBy(dx: -6, dy: -6))
            setNeedsDisplay(previewFrame.insetBy(dx: -6, dy: -6))
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), hit.isDescendant(of: toolbar) else { return nil }
        return hit
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image, !previewFrame.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setShadow(offset: .zero, blur: 5, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        context.interpolationQuality = .high
        context.draw(image, in: previewFrame)
        context.restoreGState()
    }
}

private extension ScrollPreviewState {
    var modeTip: String {
        self == .automatic
            ? String(localized: "scroll.switchToManual", table: "ScrollCapture")
            : String(localized: "scroll.startAutomatic", table: "ScrollCapture")
    }

    var notice: String? {
        switch self {
        case .manual: nil
        case .preparing: String(localized: "scroll.preparing", table: "ScrollCapture")
        case .automatic: String(localized: "scroll.automatic", table: "ScrollCapture")
        case .paused: String(localized: "scroll.paused", table: "ScrollCapture")
        case .stalled: String(localized: "scroll.stalled", table: "ScrollCapture")
        case .targetLeft: String(localized: "scroll.targetLeft", table: "ScrollCapture")
        case .bottom: String(localized: "scroll.bottom", table: "ScrollCapture")
        case .imageLimit: String(localized: "scroll.imageLimit", table: "ScrollCapture")
        case .interrupted: String(localized: "scroll.interrupted", table: "ScrollCapture")
        case .generating: String(localized: "scroll.generating", table: "ScrollCapture")
        }
    }
}
