import AppKit

/// Scroll the full, unflipped editor canvas so its existing pointer conversion,
/// text layout and shape gestures stay in the same document coordinates.
@MainActor
final class LongImageScrollView: NSScrollView {
    private let pixels: CGSize
    private var previousSize: CGSize = .zero
    private var fractionFromBottom: CGFloat = 1

    static func container(for canvas: NSView, source: EditorSource, enabled: Bool) -> NSView {
        guard enabled, source.surface == .quickActions else { return canvas }
        let pixels = CGSize(width: source.crop.width, height: source.crop.height)
        return LongImageScrollView(canvas: canvas, pixels: pixels)
    }

    private init(canvas: NSView, pixels: CGSize) {
        self.pixels = pixels
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        documentView = canvas
    }

    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: NSSize) {
        // AppKit can shift the clip origin during a resize. Record the
        // fraction before that happens, once per completed layout.
        if previousSize == contentView.bounds.size, let canvas = documentView {
            let range = canvas.frame.height - previousSize.height
            fractionFromBottom = range > 0 ? min(1, max(0, contentView.bounds.minY / range)) : 1
        }
        super.setFrameSize(newSize)
    }

    override func layout() {
        super.layout()
        let size = contentView.bounds.size
        // EditorCanvas.viewport reserves 20 pt on each side. Cap the scale
        // for narrow captures so a 32 px strip cannot grow to a huge view.
        let padding: CGFloat = 40
        guard let canvas = documentView, size.width > padding, size.height > 0,
              size != previousSize else { return }

        let scale = min(1, (size.width - padding) / pixels.width)
        let height = max(size.height, ceil(pixels.height * scale) + padding)
        canvas.setFrameSize(CGSize(width: size.width, height: height))
        contentView.scroll(to: CGPoint(x: 0, y: (height - size.height) * fractionFromBottom))
        previousSize = size
        reflectScrolledClipView(contentView)
    }
}
