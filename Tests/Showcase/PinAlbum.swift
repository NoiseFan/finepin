import AppKit
import ImageIO

/// Explicitly offscreen. There is no application, NSWindow or capture service
/// in this target. Only fresh LakeScene pixels and the product's controls draw.
@main
@MainActor
final class PinAlbum: NSObject, PinControlActions {
    func closePin() {}
    func editPin() {}
    func setHovered(_ value: Bool) {}
    func checkHoverAfterExit() {}

    private let canvas = CGSize(width: 960, height: 600)
    private let crop = CGRect(x: 120, y: 105, width: 720, height: 414)

    static func main() throws {
        let album = PinAlbum()
        try album.create()
    }

    private func paint(_ view: NSView, at origin: CGPoint, in context: CGContext) {
        precondition(view.window == nil)
        view.layoutSubtreeIfNeeded()
        NSGraphicsContext.saveGraphicsState()
        context.saveGState()
        context.translateBy(x: origin.x, y: origin.y)
        if view.isFlipped {
            context.translateBy(x: 0, y: view.bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: view.isFlipped)
        if let layer = view.layer, layer.backgroundColor != nil {
            layer.render(in: context)
        }
        view.draw(view.bounds)
        context.restoreGState()
        NSGraphicsContext.restoreGraphicsState()
        // NSButton already painted its template, including fractional alpha.
        if view is NSButton { return }
        for item in view.subviews where !item.isHidden {
            let y = view.isFlipped ? view.bounds.height - item.frame.maxY : item.frame.minY
            paint(item, at: CGPoint(x: origin.x + item.frame.minX, y: origin.y + y), in: context)
        }
    }

    private func write(_ name: String, size: CGSize, draw: (CGContext) -> Void) throws {
        let c = CGContext(data: nil, width: Int(size.width) * 2, height: Int(size.height) * 2,
                          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: 2, y: 2)
        draw(c)
        let destination = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name + ".png")
        let data = NSMutableData()
        let file = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(file, c.makeImage()!, nil)
        guard CGImageDestinationFinalize(file), let png = ScreenshotFile.rasterOnlyPNG(data as Data) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: destination, options: .atomic)
    }

    private func create() throws {
        let day = LakeScene(night: false).draw()
        let night = LakeScene(night: true).draw()
        let area = CGRect(origin: .zero, size: canvas)
        let pixels = CGRect(x: 320, y: 216, width: 1920, height: 1104)
        let still = day.cropping(to: pixels)!
        let dusk = night.cropping(to: pixels)!
        for live in [false, true] {
            try write(live ? "pin-live-selection" : "pin-static", size: canvas) { c in
                c.draw(day, in: area)
                c.setFillColor(gray: 0, alpha: 0.18)
                c.fill(area)
                c.draw(still, in: crop)
                c.setStrokeColor(gray: 1, alpha: 1)
                c.setLineWidth(2)
                c.stroke(crop)
                let toolbar = ShotToolbar(contents: .regionActions) { _ in }
                toolbar.frame = ShotToolbarLayout.frame(size: toolbar.preferredSize, beside: crop, in: area)
                toolbar.update(state: ShotToolbarState(canOutput: true))
                toolbar.layout()
                paint(toolbar, at: toolbar.frame.origin, in: c)
                let pin = PinButton(.create, target: self, action: #selector(editPin))
                pin.frame = PinPlacement.buttonFrame(for: crop, avoiding: toolbar.frame, in: area)
                paint(pin, at: pin.frame.origin, in: c)
                if live {
                    let notice = PinButton.liveNotice()
                    let width = notice.intrinsicContentSize.width + 18
                    notice.frame = CGRect(x: area.midX - width / 2, y: area.maxY - 36, width: width, height: 24)
                    paint(notice, at: notice.frame.origin, in: c)
                }
            }
        }
        for (name, frame) in [("pin-hover", still), ("pin-live-frame", dusk)] {
            try write(name, size: crop.size) { c in
                c.draw(frame, in: CGRect(origin: .zero, size: crop.size))
                let controls = PinControls(owner: self)
                controls.frame = CGRect(origin: .zero, size: crop.size)
                controls.arrange(percent: 100, detached: false)
                paint(controls, at: .zero, in: c)
            }
        }
        try write("pin-editor", size: CGSize(width: 768, height: 560)) { c in
            c.setFillColor(gray: 0.14, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: 768, height: 560))
            c.draw(still, in: CGRect(x: 24, y: 73, width: 720, height: 414))
            for (contents, y) in [(ShotToolbar.Contents.pinEditor, 503.0), (.pinOutputs, 13.0)] {
                let toolbar = ShotToolbar(contents: contents) { _ in }
                toolbar.frame.size = toolbar.preferredSize
                toolbar.update(state: ShotToolbarState(canOutput: true))
                toolbar.layout()
                paint(toolbar, at: CGPoint(x: 384 - toolbar.frame.width / 2, y: y), in: c)
            }
        }
    }
}
