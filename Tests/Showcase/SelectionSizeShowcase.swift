import AppKit
import ImageIO

/// Only generated lake pixels and a detached production size control.
@main
@MainActor
struct SelectionSizeShowcase {
    static func main() throws {
        let control = SelectionSizeControl()
        let image = CGSize(width: 1000, height: 640)
        var crop = CGRect(x: 140, y: 124, width: 600, height: 432)
        control.show(crop.size, newSelection: true)
        let fields = control.subviews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
        let lock = control.subviews.compactMap { $0 as? NSButton }.first!
        precondition(fields.count == 2 && lock.isEnabled)
        control.onCommit = { [weak control] axis, value in
            guard let control else { return }
            crop = control.state.resizing(crop, axis: axis, value: value, image: image)!
            control.show(crop.size, newSelection: false)
        }
        func submit(_ value: String, to field: NSTextField) {
            field.stringValue = value
            control.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        }
        let scene = LakeScene(night: false).draw()
        for field in fields {
            submit("S", to: field)
            precondition(fields.map(\.stringValue) == ["600", "432"])
        }
        submit("360", to: fields[1])
        precondition(crop.size == CGSize(width: 600, height: 360))
        try write("Unlocked", control, scene, crop)
        control.toggleLock()
        submit("720", to: fields[0])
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
        precondition(fields.map(\.stringValue) == ["720", "432"] && !lock.isHidden && lock.isEnabled)
        submit("360", to: fields[1])
        precondition(crop.size == CGSize(width: 600, height: 360))
        let bounds = CGRect(x: 0, y: 0, width: 500, height: 320)
        func drag(from start: CGPoint, to end: CGPoint) {
            let selection = SelectionSize.points(for: crop, in: bounds, image: image)
            let drag = control.state.adjustment(at: start, selection: selection, pixels: crop, toolActive: false)!
            let next = control.state.adjusted(drag, to: end, in: bounds, image: image)!
            crop = SelectionSize.pixels(for: next, in: bounds, image: image)!
            control.show(crop.size, newSelection: false)
        }
        precondition(control.state.handles.count == 8)
        drag(from: CGPoint(x: 370, y: 222), to: CGPoint(x: 430, y: 222))
        precondition(crop == CGRect(x: 140, y: 124, width: 720, height: 432))
        drag(from: CGPoint(x: 250, y: 150), to: CGPoint(x: 260, y: 145))
        precondition(crop == CGRect(x: 160, y: 134, width: 720, height: 432))
        precondition(control.state.lockedSize == CGSize(width: 600, height: 360))
        control.show(crop.size, newSelection: true)
        precondition(control.state.lockedSize == nil)
        print("Selection size offscreen checks passed")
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
        c.setStrokeColor(gray: 1, alpha: 1)
        c.setLineWidth(2)
        c.stroke(selection)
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
