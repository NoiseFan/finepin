import CoreGraphics
import Foundation

// All coordinates are top-left, in Quartz points on the required 1x fixture.
// The editor zoom is independent of display backing scale.
struct RectangleViewport: Equatable {
    let frame: CGRect
    let zoom: CGFloat
    let captureArea: CGRect

    init(selection: CGRect, canvas: CGRect?) throws {
        if let canvas {
            guard selection.size == CGSize(width: 184, height: 120), canvas.width > 40, canvas.height > 40 else {
                throw RunnerError.assertionFailed("rectangle viewport canvas=\(canvas) selection=\(selection)")
            }
            let fit = min((canvas.width - 40) / 184, (canvas.height - 40) / 120)
            guard fit >= 1, fit <= 16 else { throw RunnerError.desktopBlocked("rectangle zoom=\(fit)") }
            zoom = fit
            frame = CGRect(x: canvas.midX - 92 * fit, y: canvas.midY - 60 * fit,
                           width: 184 * fit, height: 120 * fit)
            // The leftmost replayed edge is at -24 image pixels. Include the
            // larger of a 2 px half-stroke and a 6 pt handle, plus AA fringe.
            // A partially visible ring still matters when its center is off-canvas.
            let reach = 24 * fit + max(2 * fit, 6) + 1
            let left = max(ceil(canvas.minX), floor(frame.minX - reach))
            let right = ceil(frame.maxX) + 8
            let area = CGRect(x: left, y: floor(frame.minY) - 4, width: right - left,
                              height: ceil(frame.maxY) - floor(frame.minY) + 8)
            guard canvas.contains(area) else { throw RunnerError.desktopBlocked("rectangle outside-canvas=\(area)") }
            captureArea = area
        } else {
            frame = selection
            captureArea = selection.integral
            zoom = 1
        }
    }

    func point(_ p: CGPoint) -> CGPoint {
        CGPoint(x: frame.minX + p.x * zoom, y: frame.minY + p.y * zoom)
    }
}

@MainActor
struct RectanglePixels {
    typealias RGB = RegionCopyFixture.RGB
    let bytes: [UInt8]
    let area: CGRect

    init(_ image: CGImage, area: CGRect) throws {
        let w = image.width, h = image.height
        guard area.size == CGSize(width: w, height: h), area == area.integral, w <= 4096, h <= 4096,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                      | CGBitmapInfo.byteOrder32Big.rawValue), let data = ctx.data else {
            throw RunnerError.assertionFailed("rectangle bitmap expected=\(area) actual=\(w)x\(h)")
        }
        ctx.setBlendMode(.copy)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: w * h * 4))
        self.area = area
    }

    private static let red = RGB(red: 255, green: 74, blue: 77)
    private static func grid(_ x: CGFloat, _ y: CGFloat, palette: [RGB]) -> RGB {
        if (-53 ..< -40).contains(x), (-29 ..< -20).contains(y) { return palette[3] }
        return palette[(y < 0 ? 0 : 2) + (x < 0 ? 0 : 1)]
    }

    static func verifyPNG(_ png: Data, palette: [RGB]) throws {
        guard palette.count == 4 else { throw RunnerError.assertionFailed("rectangle palette") }
        let bitmap = try RectanglePixels(RegionSavePNGE2E.decodePNG(png), area: CGRect(x: 0, y: 0, width: 184, height: 120))
        // An independent 4 px mitered stroke, including all eight handle positions and the dashed path.
        for y in 0..<120 {
            for x in 0..<184 {
                let outer = (16..<154).contains(x) && (20..<86).contains(y)
                let inner = (20..<150).contains(x) && (24..<82).contains(y)
                let expected = outer && !inner ? red : grid(CGFloat(x - 80), CGFloat(y - 40), palette: palette)
                let i = (184 * y + x) * 4
                guard bitmap.matches(i, expected, tolerance: 0) else {
                    throw RunnerError.assertionFailed("rectangle-png x=\(x) y=\(y) expected=\(expected),255 actual=\(bitmap.bytes[i...i+3])")
                }
            }
        }
    }

    private func matches(_ i: Int, _ color: RGB, tolerance: Int) -> Bool {
        bytes[i+3] == 255 && abs(Int(bytes[i]) - Int(color.red)) <= tolerance
            && abs(Int(bytes[i+1]) - Int(color.green)) <= tolerance
            && abs(Int(bytes[i+2]) - Int(color.blue)) <= tolerance
    }

    // Return the first discrepancy for bounded polling while the compositor catches up.
    func mismatch(view: RectangleViewport, editor: Bool, cropped: Bool, mark: CGRect?,
                  selected: Bool, palette: [RGB]) -> String? {
        let frame = view.frame, z = view.zoom
        guard palette.count == 4, area.contains(frame) else { return "invalid-palette-or-frame" }
        let w = Int(area.width)
        let rect = mark.map { CGRect(origin: view.point($0.origin), size: CGSize(width: $0.width*z, height: $0.height*z)) }
        // Only the left edge may leave this scenario. Validate before forming
        // scan ranges or indexing a ring to keep bad geometry a reported failure.
        if let r = rect {
            guard r.width >= 30, r.height >= 30, r.minY >= frame.minY + 7,
                  r.maxY <= frame.maxY - 7, r.minX < frame.maxX - 7,
                  r.maxX <= frame.maxX - 7, r.midX >= frame.minX + 7 else { return "unexpected-mark-geometry" }
        }
        let anchors = rect.map { r in
            [r.minX, r.midX, r.maxX].flatMap { x in
                [r.minY, r.midY, r.maxY].compactMap { y in
                    x == r.midX && y == r.midY ? nil : CGPoint(x: x, y: y)
                }
            }
        } ?? []
        let handles = selected ? anchors : []
        func index(_ x: CGFloat, _ y: CGFloat) -> Int {
            4 * (Int(y - area.minY) * w + Int(x - area.minX))
        }
        for p in anchors where frame.contains(p) {
            let i = index(p.x, p.y)
            let white = bytes[i] >= 240 && bytes[i+1] >= 240 && bytes[i+2] >= 240
            if white != selected { return "handle=\(p) expectedWhite=\(selected) rgba=\(bytes[i...i+3])" }
            if selected {
                let ring = index(p.x + 5, p.y)
                if bytes[ring] > 100 || bytes[ring+1] > 100 || bytes[ring+2] > 100 {
                    return "missing-black-ring=\(p) rgba=\(bytes[ring...ring+3])"
                }
            }
        }
        // Compare every fully outside pixel to the unobstructed right gutter
        // on the same row. This catches the guide and the black/white handles
        // as well as the red stroke, regardless of the editor background.
        if editor {
            guard area.contains(view.captureArea) else { return "incomplete-crop-gutter" }
            let left = Int(view.captureArea.minX - area.minX)
            let end = Int(floor(frame.minX) - area.minX)
            let reference = Int(ceil(frame.maxX) - area.minX) + 4
            for row in 0..<Int(area.height) {
                let ref = (row * w + reference) * 4
                for column in left..<end {
                    let i = (row * w + column) * 4
                    for channel in 0..<4 where abs(Int(bytes[i+channel]) - Int(bytes[ref+channel])) > 4 {
                        return "crop-leak=\(area.minX + CGFloat(column)),\(area.minY + CGFloat(row))"
                            + " expected=\(bytes[ref...ref+3]) actual=\(bytes[i...i+3])"
                    }
                }
            }
        }
        // Ignore interpolation seams and the overlay's resize knobs.
        let sx: CGFloat = cropped ? 80 : 120, sy: CGFloat = cropped ? 40 : 64
        let margin: CGFloat = editor ? 2 : 7
        let safe = frame.insetBy(dx: margin, dy: margin)
        for row in stride(from: 0, to: Int(area.height), by: 2) {
            let y = area.minY + CGFloat(row) + 0.5
            for column in stride(from: 0, to: w, by: 2) {
                let x = area.minX + CGFloat(column) + 0.5
                let i = (row * w + column) * 4
                guard safe.contains(CGPoint(x: x, y: y)) else { continue }
                let gx = (x - frame.minX) / z - sx, gy = (y - frame.minY) / z - sy
                if abs(gx) < 1.1 || abs(gy) < 1.1 { continue }
                if (-55 ... -38).contains(gx), (-31 ... -18).contains(gy),
                   !((-51 ... -42).contains(gx) && (-27 ... -22).contains(gy)) { continue }
                if let r = rect {
                    let dx = min(abs(x-r.minX), abs(x-r.maxX)), dy = min(abs(y-r.minY), abs(y-r.maxY))
                    let band = 2*z + 1
                    if min(dx,dy) <= band && r.insetBy(dx: -band, dy: -band).contains(CGPoint(x: x, y: y)) { continue }
                    if handles.contains(where: { abs(x-$0.x) < 7 && abs(y-$0.y) < 7 }) { continue }
                }
                if !matches(i, Self.grid(gx, gy, palette: palette), tolerance: 12) {
                    return "grid=\(gx),\(gy) sample=\(x),\(y) rgba=\(bytes[i...i+3])"
                }
            }
        }
        guard let r = rect else { return nil }
        // Scan each visible edge between handles. Require the original red
        // stroke, and alternate dark guide segments and red gaps on its axis.
        for horizontal in [true, false] {
            for edge in horizontal ? [r.minY, r.maxY] : [r.minX, r.maxX] {
                if !horizontal && edge < frame.minX { continue }
                let lo = horizontal ? max(r.minX, frame.minX) : r.minY
                let hi = horizontal ? r.maxX : r.maxY
                var gaps = 0, dashes = 0, samples = 0
                for v in Int(ceil(lo + 3))..<Int(floor(hi - 3)) {
                    let axis = CGFloat(v) + 0.5
                    let p = horizontal ? CGPoint(x: axis, y: edge) : CGPoint(x: edge, y: axis)
                    if handles.contains(where: { abs(p.x-$0.x) < 7 && abs(p.y-$0.y) < 7 }) { continue }
                    func at(_ delta: CGFloat) -> Int {
                        horizontal ? index(axis, edge + delta) : index(edge + delta, axis)
                    }
                    let shoulder = (edge.rounded() + (edge - floor(edge) < 0.5 ? 1.5 : -1.5)) - edge
                    if !matches(at(shoulder), Self.red, tolerance: 18) { return "missing-stroke=\(p)" }
                    let center = min(bytes[at(-0.5)], bytes[at(0.5)])
                    if center < 175 { dashes += 1 }
                    if center > 220 { gaps += 1 }
                    samples += 1
                }
                if samples == 0 || (selected && samples >= 12 && (gaps == 0 || dashes == 0)) || (!selected && dashes > 0) {
                    return "edge=\(edge) samples=\(samples) dashes=\(dashes) gaps=\(gaps)"
                }
            }
        }
        return nil
    }
}
