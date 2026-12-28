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
    struct ShortcutHintLayout {
        let textRect: CGRect
        let backgroundRect: CGRect
    }

    let image: CGImage
    let displayID: CGDirectDisplayID
    private let onDrag: (CGRect) -> Void
    private let onClick: (CGPoint) -> Void
    private let onPointerDown: (CGPoint, Bool) -> Bool
    private let onPointerMove: (CGPoint) -> Void
    private let onPointerUp: (CGPoint, Bool) -> Bool
    private let onShiftChanged: (Bool) -> Void
    private let onZoomIn: () -> Void
    private let onZoomOut: () -> Void
    private let onCopyColor: () -> Void
    private let onCopyCapture: () -> Void
    private let onSaveCapture: () -> Void
    private let onOpenEditor: () -> Void
    private let onFullScreen: (NSEvent) -> Void
    private let onRestore: (NSEvent) -> Void
    private let onCancel: () -> Void
    private var dragStart: CGPoint?
    private var isDragging = false
    private var windowGestureOwned = false
    private var trackingArea: NSTrackingArea?
    var showsWaitingHint = true { didSet { needsDisplay = true } }
    var windowSelectionMode = false { didSet { needsDisplay = true } }
    var selectedWindowRects: [CGRect] = [] { didSet { needsDisplay = true } }
    var hoveredWindowRect: CGRect? { didSet { needsDisplay = true } }
    var windowSelectionMessage: String? { didSet { needsDisplay = true } }
    private var magnifierSampler: MagnifierSampler?
    private var magnifierZoom = MagnifierZoom()
    private var magnifierSample: MagnifierSampler.Sample?
    private var magnifierPlacement: MagnifierPlacement?
    var magnifierVisible = true { didSet { needsDisplay = true } }
    var selection: CGRect? {
        didSet {
            needsDisplay = true
        }
    }
    var previewImage: CGImage? {
        didSet {
            needsDisplay = true
        }
    }

    init(image: CGImage,
         displayID: CGDirectDisplayID,
         onDrag: @escaping (CGRect) -> Void,
         onClick: @escaping (CGPoint) -> Void,
         onPointerDown: @escaping (CGPoint, Bool) -> Bool,
         onPointerMove: @escaping (CGPoint) -> Void,
         onPointerUp: @escaping (CGPoint, Bool) -> Bool,
         onShiftChanged: @escaping (Bool) -> Void,
         onZoomIn: @escaping () -> Void,
         onZoomOut: @escaping () -> Void,
         onCopyColor: @escaping () -> Void,
         onCopyCapture: @escaping () -> Void,
         onSaveCapture: @escaping () -> Void,
         onOpenEditor: @escaping () -> Void,
         onFullScreen: @escaping (NSEvent) -> Void,
         onRestore: @escaping (NSEvent) -> Void,
         onCancel: @escaping () -> Void) {
        self.image = image
        self.displayID = displayID
        self.onDrag = onDrag
        self.onClick = onClick
        self.onPointerDown = onPointerDown
        self.onPointerMove = onPointerMove
        self.onPointerUp = onPointerUp
        self.onShiftChanged = onShiftChanged
        self.onZoomIn = onZoomIn
        self.onZoomOut = onZoomOut
        self.onCopyColor = onCopyColor
        self.onCopyCapture = onCopyCapture
        self.onSaveCapture = onSaveCapture
        self.onOpenEditor = onOpenEditor
        self.onFullScreen = onFullScreen
        self.onRestore = onRestore
        self.onCancel = onCancel
        super.init(frame: .zero)
        wantsLayer = true
        magnifierSampler = MagnifierSampler(image: image)
#if DEBUG
        Self.validateMagnifierZoomKeyMapping()
#endif
#if DEBUG
        Self.validateShortcutHintLayout()
#endif
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.activeAlways, .mouseMoved, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let previewImage {
            NSColor.black.withAlphaComponent(0.78).setFill()
            bounds.fill(using: .sourceOver)
            let available = bounds.insetBy(dx: min(80, bounds.width * 0.08),
                                           dy: min(80, bounds.height * 0.08))
            let imageSize = CGSize(width: previewImage.width, height: previewImage.height)
            let scale = min(available.width / max(imageSize.width, 1),
                            available.height / max(imageSize.height, 1))
            let previewSize = CGSize(width: imageSize.width * scale,
                                     height: imageSize.height * scale)
            let previewRect = CGRect(x: available.midX - previewSize.width / 2,
                                     y: available.midY - previewSize.height / 2,
                                     width: previewSize.width,
                                     height: previewSize.height)
            NSColor.white.setFill()
            previewRect.fill(using: .sourceOver)
            NSImage(cgImage: previewImage, size: previewSize).draw(in: previewRect)
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: previewRect)
            border.lineWidth = 2
            border.stroke()
        } else {
            NSImage(cgImage: image, size: bounds.size).draw(in: bounds)
            NSColor.black.withAlphaComponent(0.18).setFill()
            dirtyRect.fill(using: .sourceOver)
        }

        if showsWaitingHint {
            let hint = String(localized: "capture.shortcut.hint")
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor.white
            ]
            if let layout = Self.shortcutHintLayout(text: hint, bounds: bounds, attributes: attributes) {
                NSColor.black.withAlphaComponent(0.72).setFill()
                layout.backgroundRect.fill(using: .sourceOver)
                (hint as NSString).draw(with: layout.textRect,
                                        options: [.usesLineFragmentOrigin, .usesFontLeading],
                                        attributes: attributes)
            }
        }

        if (windowSelectionMode && selection == nil) || previewImage != nil {
            for rect in selectedWindowRects {
                NSColor.systemGreen.setStroke()
                let path = NSBezierPath(rect: rect)
                path.lineWidth = 3
                path.stroke()
            }
            if let hoveredWindowRect {
                NSColor.systemYellow.setStroke()
                let path = NSBezierPath(rect: hoveredWindowRect)
                path.lineWidth = 2
                path.setLineDash([6, 4], count: 2, phase: 0)
                path.stroke()
            }
            if let windowSelectionMessage {
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                    .foregroundColor: NSColor.white
                ]
                let rect = CGRect(x: 24, y: 24, width: bounds.width - 48, height: 22)
                NSColor.black.withAlphaComponent(0.72).setFill()
                rect.insetBy(dx: -10, dy: -5).fill(using: .sourceOver)
                (windowSelectionMessage as NSString).draw(in: rect, withAttributes: attributes)
            }
        }

        if magnifierVisible, let sample = magnifierSample, let placement = magnifierPlacement {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: placement.frame).addClip()
            let image = NSImage(cgImage: sample.patch,
                                size: CGSize(width: 120, height: 120))
            image.draw(in: placement.frame.offsetBy(dx: -placement.drawingOrigin.x,
                                                     dy: -placement.drawingOrigin.y),
                       from: .zero, operation: .copy, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            NSColor.systemBlue.setStroke()
            let border = NSBezierPath(rect: placement.frame)
            border.lineWidth = 2
            border.stroke()
            let cell = CGFloat(120 / max(sample.patch.width, 1))
            let crosshair = CGPoint(x: placement.frame.minX + placement.drawingOrigin.x
                                      + sample.centerCell.x * cell + cell / 2,
                                    y: placement.frame.minY + placement.drawingOrigin.y
                                      + sample.centerCell.y * cell + cell / 2)
            NSColor.systemBlue.setStroke()
            let cross = NSBezierPath()
            cross.move(to: CGPoint(x: crosshair.x - 8, y: crosshair.y))
            cross.line(to: CGPoint(x: crosshair.x + 8, y: crosshair.y))
            cross.move(to: CGPoint(x: crosshair.x, y: crosshair.y - 8))
            cross.line(to: CGPoint(x: crosshair.x, y: crosshair.y + 8))
            cross.lineWidth = 2
            cross.stroke()
            if let color = sample.colorHex {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: NSColor.white
                ]
                let badge = CGRect(x: placement.frame.minX + 6,
                                   y: placement.frame.minY + 6,
                                   width: 76, height: 18)
                NSColor.black.withAlphaComponent(0.75).setFill()
                badge.fill(using: .sourceOver)
                (color as NSString).draw(in: badge, withAttributes: attrs)
            }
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

    static func shortcutHintLayout(text: String,
                                   bounds: CGRect,
                                   attributes: [NSAttributedString.Key: Any]) -> ShortcutHintLayout? {
        let horizontalInset: CGFloat = 24
        let verticalInset: CGFloat = 24
        let textPadding: CGFloat = 20
        let maximumTextWidth = bounds.width - horizontalInset * 2 - textPadding
        let maximumTextHeight = bounds.height - verticalInset * 2 - 10
        guard maximumTextWidth > 0, maximumTextHeight > 0 else { return nil }
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: maximumTextWidth, height: maximumTextHeight),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes
        ).integral
        guard measured.width > 0, measured.height > 0, measured.height <= maximumTextHeight else { return nil }
        let textRect = CGRect(x: horizontalInset,
                              y: horizontalInset,
                              width: min(maximumTextWidth, measured.width),
                              height: measured.height)
        let backgroundRect = textRect.insetBy(dx: -10, dy: -5)
        guard bounds.contains(backgroundRect) else { return nil }
        return ShortcutHintLayout(textRect: textRect, backgroundRect: backgroundRect)
    }

#if DEBUG
    static func validateShortcutHintLayout() {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        assert(shortcutHintLayout(text: "Press F for full screen · R to restore last region",
                                  bounds: CGRect(x: 0, y: 0, width: 25, height: 29),
                                  attributes: attributes) == nil)
        assert(shortcutHintLayout(text: String(localized: "capture.shortcut.hint"),
                                  bounds: CGRect(x: 0, y: 0, width: 240, height: 180),
                                  attributes: attributes) != nil)
    }
#endif

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragStart = convert(event.locationInWindow, from: nil)
        isDragging = false
        windowGestureOwned = onPointerDown(dragStart ?? .zero, event.modifierFlags.contains(.shift))
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let current = convert(event.locationInWindow, from: nil)
        if windowGestureOwned {
            onPointerMove(current)
            return
        }
        if !isDragging {
            guard RegionSelectionPolicy.acceptedDrag(from: start, to: current) != nil else { return }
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
        let consumed = windowGestureOwned && onPointerUp(current, event.modifierFlags.contains(.shift))
        windowGestureOwned = false
        if consumed { return }
        if let finalRect = RegionSelectionPolicy.finalDragRect(from: start,
                                                               to: current,
                                                               wasDragging: isDragging) {
            onDrag(finalRect)
        } else if RegionSelectionPolicy.shouldTreatAsClick(from: start,
                                                           to: current,
                                                           wasDragging: isDragging) {
            onClick(current)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        onPointerMove(convert(event.locationInWindow, from: nil))
    }

    override func flagsChanged(with event: NSEvent) {
        onShiftChanged(event.modifierFlags.contains(.shift))
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 53:
            onCancel()
        case 3 where modifiers.isEmpty:
            onFullScreen(event)
        case 15 where modifiers.isEmpty:
            onRestore(event)
        case 24 where modifiers.isEmpty || modifiers == .shift:
            onZoomIn()
        case 27 where modifiers.isEmpty:
            onZoomOut()
        case 8 where modifiers.isEmpty:
            onCopyColor()
        case 36, 76:
            onCopyCapture()
        case 8 where modifiers == .command:
            onCopyCapture()
        case 1 where modifiers == .command:
            onSaveCapture()
        case 31 where modifiers == .command:
            onOpenEditor()
        default:
            super.keyDown(with: event)
        }
    }

    func updateMagnifier(at point: CGPoint) {
        guard magnifierVisible, let magnifierSampler else { return }
        magnifierSample = magnifierSampler.sample(at: point, in: bounds, zoom: magnifierZoom)
        magnifierPlacement = magnifierSample.flatMap { _ in
            MagnifierPlacement(pointer: point, canvas: bounds, selection: selection)
        }
        needsDisplay = true
    }

#if DEBUG
    static func magnifierZoomDirection(keyCode: UInt16,
                                       modifiers: NSEvent.ModifierFlags) -> Bool? {
        let allowed = modifiers.intersection(.deviceIndependentFlagsMask)
        switch keyCode {
        case 24 where allowed.isEmpty || allowed == .shift: return true
        case 27 where allowed.isEmpty: return false
        default: return nil
        }
    }

    static func validateMagnifierZoomKeyMapping() {
        assert(magnifierZoomDirection(keyCode: 24, modifiers: []) == true)
        assert(magnifierZoomDirection(keyCode: 24, modifiers: .shift) == true)
        assert(magnifierZoomDirection(keyCode: 27, modifiers: []) == false)
        assert(magnifierZoomDirection(keyCode: 20, modifiers: []) == nil)
        assert(magnifierZoomDirection(keyCode: 24, modifiers: .command) == nil)
        assert(magnifierZoomDirection(keyCode: 27, modifiers: .option) == nil)
    }
#endif

    func changeMagnifierZoom(increasing: Bool) {
        magnifierZoom = increasing ? magnifierZoom.zoomIn() : magnifierZoom.zoomOut()
        if let eventPoint = window?.mouseLocationOutsideOfEventStream {
            updateMagnifier(at: convert(eventPoint, from: nil))
        }
    }

    func setMagnifierVisible(_ visible: Bool) {
        magnifierVisible = visible
        if !visible {
            magnifierSample = nil
            magnifierPlacement = nil
        }
    }

    @MainActor
    func copyMagnifierColor(to pasteboard: NSPasteboard) -> Bool {
        MagnifierSampler.copyColor(magnifierSample?.colorHex, to: pasteboard)
    }
}
