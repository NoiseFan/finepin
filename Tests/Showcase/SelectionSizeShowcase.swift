import AppKit
import ImageIO

/// Only generated lake pixels and a detached production size control.
@main
@MainActor
struct SelectionSizeShowcase {
    static func main() throws {
        for scale in [1, 2] { checkBorder(scale: scale) }
        let control = SelectionSizeControl()
        let image = CGSize(width: 1000, height: 640)
        var crop = CGRect(x: 140, y: 124, width: 600, height: 432)
        let bounds = CGRect(x: 0, y: 0, width: 500, height: 320)
        var selection = SelectionSize.points(for: crop, in: bounds, image: image)
        control.show(selection.size, newSelection: true)
        let fields = control.subviews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
        let lock = control.subviews.compactMap { $0 as? NSButton }.first!
        precondition(fields.count == 2 && lock.isEnabled && lock.image != nil)
        precondition(control.frame.size == CGSize(width: 128, height: 25))
        precondition(fields.allSatisfy { $0.toolTip?.contains("pt") == true && $0.accessibilityLabel() == $0.toolTip })
        control.onCommit = { [weak control] axis, value in
            guard let control else { return }
            guard let next = control.state.resizing(selection, axis: axis, value: value, in: bounds) else { return }
            selection = next
            crop = SelectionSize.pixels(for: next, in: bounds, image: image)!
            control.show(selection.size, newSelection: false)
        }
        func submit(_ value: String, to field: NSTextField) {
            field.stringValue = value
            control.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        }
        let scene = LakeScene(night: false).draw()
        for field in fields {
            submit("S", to: field)
            precondition(fields.map(\.stringValue) == ["300", "216"])
        }
        submit("180", to: fields[1])
        precondition(crop.size == CGSize(width: 600, height: 360))
        try write("Unlocked", control, scene, crop)
        control.toggleLock()
        submit("360", to: fields[0])
        precondition(crop.size == CGSize(width: 720, height: 432))
        try write("Locked", control, scene, crop)

        control.setFrozenPoints(CGSize(width: 360, height: 216))
        precondition(control.state.handles.isEmpty)
        let label = control.subviews.compactMap { $0 as? NSTextField }.first { !$0.isHidden }!
        precondition(!label.isEditable && !label.isSelectable && label.stringValue == "360 × 216 pt")
        precondition(fields.allSatisfy { $0.isHidden && !$0.isEnabled && !$0.isEditable && !$0.isSelectable })
        precondition(lock.isHidden && !lock.isEnabled)
        for item in [fields[0], lock, fields[1]] {
            let center = CGPoint(x: control.frame.minX + item.frame.midX, y: control.frame.minY + item.frame.midY)
            precondition(control.hitTest(center) === control)
        }
        control.toggleLock()
        control.show(CGSize(width: 720, height: 12000), newSelection: false)
        submit("111", to: fields[0])
        submit("222", to: fields[1])
        precondition(label.stringValue == "360 × 216 pt" && crop.size == CGSize(width: 720, height: 432))
        try write("Disabled", control, scene, crop)

        control.setFrozenPoints(nil)
        precondition(fields.allSatisfy { !$0.isHidden && $0.isEditable && $0.isEnabled })
        precondition(fields.map(\.stringValue) == ["360", "216"] && !lock.isHidden && lock.isEnabled)
        submit("180", to: fields[1])
        precondition(crop.size == CGSize(width: 600, height: 360))
        func drag(from start: CGPoint, to end: CGPoint) {
            let selection = SelectionSize.points(for: crop, in: bounds, image: image)
            let drag = control.state.adjustment(at: start, selection: selection, pixels: crop, toolActive: false)!
            let next = control.state.adjusted(drag, to: end, in: bounds, image: image)!
            crop = SelectionSize.pixels(for: next, in: bounds, image: image)!
            control.show(next.size, newSelection: false)
        }
        precondition(control.state.handles.count == 8)
        drag(from: CGPoint(x: 370, y: 222), to: CGPoint(x: 430, y: 222))
        precondition(crop == CGRect(x: 140, y: 124, width: 720, height: 432))
        drag(from: CGPoint(x: 250, y: 150), to: CGPoint(x: 260, y: 145))
        precondition(crop == CGRect(x: 160, y: 134, width: 720, height: 432))
        precondition(control.state.lockedSize == CGSize(width: 300, height: 180))
        control.show(SelectionSize.points(for: crop, in: bounds, image: image).size, newSelection: true)
        precondition(control.state.lockedSize == nil)
        print("Selection size offscreen checks passed")
    }

    private static func checkBorder(scale: Int) {
        let control = SelectionSizeControl()
        let size = 100 * scale
        let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let offset = ((size - y - 1) * size + x) * 4
            let p = c.data!.assumingMemoryBound(to: UInt8.self) + offset
            return [p[0], p[1], p[2], p[3]]
        }
        let blue: [UInt8] = [0, 119, 246, 255]
        let rect = CGRect(x: 10, y: 10, width: 80, height: 80)
        for frozen in [false, true, false] {
            control.setFrozenPoints(frozen ? rect.size : nil)
            c.clear(CGRect(x: 0, y: 0, width: 100, height: 100))
            control.drawOutline(in: rect, context: c)
            control.drawHandles(in: rect, context: c)
            for x in [10 * scale, 90 * scale] {
                let middle = (x - 3 * scale ..< x + 3 * scale).map { pixel($0, 50 * scale)[3] }
                precondition(middle.filter { $0 > 0 }.count == 2)
                for offset in [-1, 0] {
                    let edge = pixel(x + offset, 50 * scale)
                    if scale == 2 { precondition(edge == blue) }
                    else { precondition((126...129).contains(edge[3])) }
                }
                for y in [10 * scale, 90 * scale] {
                    let sign = y < size / 2 ? 1 : -1
                    let last = y + sign * (25 * scale - 1)
                    let arm = (x - 3 * scale ..< x + 3 * scale).map { pixel($0, last) }
                    precondition(arm.filter { $0 == blue }.count == (frozen ? (scale == 2 ? 2 : 0) : 4 * scale))
                    precondition(pixel(x - 2 * scale, y + sign * 26 * scale)[3] == 0)
                    precondition((pixel(x - 2 * scale, y - 2 * scale) == blue) == !frozen)
                }
            }
        }
        // Hide one corner to expose the two independent half-length caps.
        let small = CGRect(x: 10, y: 10, width: 16, height: 24)
        c.clear(rect.insetBy(dx: -4, dy: -4))
        control.drawHandles(in: small, context: c) { $0 == small.origin }
        precondition(pixel(18 * scale - 1, 10 * scale)[3] == 0 && pixel(18 * scale, 10 * scale) == blue)
        precondition(pixel(10 * scale, 22 * scale - 1)[3] == 0 && pixel(10 * scale, 22 * scale) == blue)
    }

    private static func write(_ mode: String, _ control: SelectionSizeControl, _ scene: CGImage, _ crop: CGRect) throws {
        let c = CGContext(data: nil, width: 1000, height: 640, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: 2, y: 2)
        let bounds = CGRect(x: 0, y: 0, width: 500, height: 320)
        let selection = SelectionSize.points(for: crop, in: bounds, image: CGSize(width: 1000, height: 640))
        c.draw(scene, in: bounds)
        c.setFillColor(gray: 0, alpha: 0.18)
        c.fill(bounds)
        c.saveGState()
        c.clip(to: selection)
        c.draw(scene, in: bounds)
        c.restoreGState()
        control.drawOutline(in: selection, context: c)
        control.drawHandles(in: selection, context: c)
        control.frame = SelectionSize.frame(size: control.frame.size, beside: selection, in: bounds, avoiding: [])
        control.layoutSubtreeIfNeeded()
        precondition(control.window == nil)
        c.saveGState()
        c.translateBy(x: control.frame.minX, y: control.frame.minY)
        control.displayIgnoringOpacity(control.bounds, in: NSGraphicsContext(cgContext: c, flipped: false))
        c.restoreGState()
        let data = NSMutableData()
        let file = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(file, c.makeImage()!, nil)
        guard CGImageDestinationFinalize(file), let png = ScreenshotFile.rasterOnlyPNG(data as Data) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        try png.write(to: dir.appendingPathComponent("SelectionSize" + mode + ".png"), options: .atomic)
    }
}
