import AppKit
import CoreGraphics

@MainActor
final class SelectionOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(frame: NSRect) {
        super.init(contentRect: frame,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
    }
}

@MainActor
final class SelectionOverlayView: NSView {
    let image: CGImage
    let displayID: CGDirectDisplayID
    private let onDrag: (CGRect) -> Void
    private let onClick: (CGPoint) -> Void
    private let onFullScreen: (NSEvent) -> Void
    private let onRestore: (NSEvent) -> Void
    private let onCancel: () -> Void
    private let onConfirm: () -> Void
    private var dragStart: CGPoint?
    private var isDragging = false
    var showsWaitingHint = true { didSet { needsDisplay = true } }
    var selection: CGRect? {
        didSet {
            needsDisplay = true
        }
    }

    init(image: CGImage,
         displayID: CGDirectDisplayID,
         onDrag: @escaping (CGRect) -> Void,
         onClick: @escaping (CGPoint) -> Void,
         onFullScreen: @escaping (NSEvent) -> Void,
         onRestore: @escaping (NSEvent) -> Void,
         onCancel: @escaping () -> Void,
         onConfirm: @escaping () -> Void) {
        self.image = image
        self.displayID = displayID
        self.onDrag = onDrag
        self.onClick = onClick
        self.onFullScreen = onFullScreen
        self.onRestore = onRestore
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSImage(cgImage: image, size: bounds.size).draw(in: bounds)
        NSColor.black.withAlphaComponent(0.18).setFill()
        dirtyRect.fill(using: .sourceOver)

        if showsWaitingHint {
            let hint = String(localized: "capture.shortcut.hint")
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor.white
            ]
            let hintRect = CGRect(x: 24, y: 24, width: 180, height: 22)
            NSColor.black.withAlphaComponent(0.72).setFill()
            hintRect.insetBy(dx: -10, dy: -5).fill(using: .sourceOver)
            (hint as NSString).draw(in: hintRect, withAttributes: attributes)
        }

        guard let selection else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: selection).addClip()
        NSImage(cgImage: image, size: bounds.size).draw(in: bounds)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.setStroke()
        let path = NSBezierPath(rect: selection)
        path.lineWidth = 2
        path.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragStart = convert(event.locationInWindow, from: nil)
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let current = convert(event.locationInWindow, from: nil)
        if !isDragging {
            let distance = hypot(current.x - start.x, current.y - start.y)
            guard distance >= 4 else { return }
            isDragging = true
        }
        onDrag(CGRect(x: min(start.x, current.x),
                      y: min(start.y, current.y),
                      width: abs(current.x - start.x),
                      height: abs(current.y - start.y)))
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil; isDragging = false }
        guard let start = dragStart else { return }
        let current = convert(event.locationInWindow, from: nil)
        let distance = hypot(current.x - start.x, current.y - start.y)
        if isDragging || distance >= 4 {
            onDrag(CGRect(x: min(start.x, current.x),
                          y: min(start.y, current.y),
                          width: abs(current.x - start.x),
                          height: abs(current.y - start.y)))
        } else {
            onClick(current)
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53:
            onCancel()
        case 3 where event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty:
            onFullScreen(event)
        case 15 where event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty:
            onRestore(event)
        case 36, 76:
            onConfirm()
        case 1 where event.modifierFlags.contains(.command):
            onConfirm()
        default:
            super.keyDown(with: event)
        }
    }
}
