import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
@MainActor
enum RectangleHistorySmoke {
    static let palette: [RectanglePixels.RGB] = [
        .init(red: 220, green: 38, blue: 38), .init(red: 23, green: 182, blue: 77),
        .init(red: 23, green: 85, blue: 212), .init(red: 123, green: 149, blue: 17)
    ]
    static let final = CGRect(x: 18, y: 22, width: 134, height: 62)
    static let moved = CGRect(x: -10, y: 30, width: 112, height: 52)
    static let resized = CGRect(x: -10, y: 30, width: 134, height: 62)

    static func main() {
        do {
            try check()
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }

    static func image(_ rect: CGRect?, zoom: CGFloat, margin: CGFloat, feedback: Bool,
                      fault: String = "", quick: Bool = false, canvasWidth: Int? = nil,
                      background: RectanglePixels.RGB? = nil) throws -> CGImage {
        let width = canvasWidth ?? Int((quick ? 224 : 184) * zoom + 2 * margin)
        let height = Int((quick ? 144 : 120) * zoom + 2 * margin)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw RunnerError.assertionFailed("fixture bitmap")
        }
        if let background {
            c.setFillColor(red: CGFloat(background.red)/255, green: CGFloat(background.green)/255,
                           blue: CGFloat(background.blue)/255, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        let left = canvasWidth == nil ? margin : (CGFloat(width) - 184 * zoom) / 2
        c.translateBy(x: left, y: CGFloat(height) - margin)
        c.scaleBy(x: zoom, y: -zoom)
        c.saveGState()
        let splitX = quick ? 120 : 80, splitY = quick ? 64 : 40
        c.clip(to: CGRect(x: 0, y: 0, width: splitX + 104, height: splitY + 80))
        for (index, rgb) in palette.enumerated() {
            c.setFillColor(red: CGFloat(rgb.red)/255, green: CGFloat(rgb.green)/255, blue: CGFloat(rgb.blue)/255, alpha: 1)
            c.fill(CGRect(x: index % 2 == 0 ? 0 : splitX, y: index < 2 ? 0 : splitY,
                          width: index % 2 == 0 ? splitX : 104, height: index < 2 ? splitY : 80))
        }
        if fault != "marker" { c.fill(CGRect(x: splitX - 53, y: splitY - 29, width: 13, height: 9)) }
        if let rect {
            c.setStrokeColor(red: 1, green: 74.0/255, blue: 77.0/255, alpha: 1)
            c.stroke(rect, width: 4)
            if feedback || fault == "guide" {
                c.setStrokeColor(gray: 0, alpha: 1)
                c.setLineDash(phase: 0, lengths: [3/zoom, 2/zoom])
                if fault != "no-guide" { c.stroke(rect, width: 1/zoom) }
                c.setLineDash(phase: 0, lengths: [])
                c.setFillColor(gray: 1, alpha: 1)
                c.setLineWidth(2/zoom)
                if feedback {
                    for x in [rect.minX, rect.midX, rect.maxX] {
                        for y in [rect.minY, rect.midY, rect.maxY] where x != rect.midX || y != rect.midY {
                            let disk = CGRect(x: x-5/zoom, y: y-5/zoom, width: 10/zoom, height: 10/zoom)
                            c.fillEllipse(in: disk)
                            c.strokeEllipse(in: disk)
                        }
                    }
                }
            }
        }
        c.restoreGState()
        // Only the out-of-image portion is wrong. Leave all in-image anchors intact.
        if let rect, fault == "left-edge" {
            c.setFillColor(red: 1, green: 74.0/255, blue: 77.0/255, alpha: 1)
            c.fill(CGRect(x: rect.minX - 2, y: rect.minY, width: 4, height: rect.height))
        }
        if let rect, fault == "left-handle" {
            let center = CGRect(x: rect.minX, y: rect.midY, width: 0, height: 0)
            let disk = center.insetBy(dx: -5/zoom, dy: -5/zoom)
            c.setFillColor(gray: 1, alpha: 1)
            c.setStrokeColor(gray: 0, alpha: 1)
            c.setLineWidth(2/zoom)
            c.fillEllipse(in: disk)
            c.strokeEllipse(in: disk)
        }
        if fault == "leak" {
            c.setFillColor(red: 1, green: 74.0/255, blue: 77.0/255, alpha: 1)
            c.fill(CGRect(x: -5, y: 29, width: 5, height: 3))
        }
        if fault == "alpha" { c.clear(CGRect(x: 0, y: 0, width: 1, height: 1)) }
        if fault == "handle" {
            c.setFillColor(gray: 1, alpha: 1)
            c.fill(CGRect(x: 85, y: 22, width: 1, height: 1))
        }
        guard let image = c.makeImage() else { throw RunnerError.assertionFailed("fixture image") }
        return image
    }

    static func png(_ fault: String) throws -> Data {
        let rect = fault == "shift" ? final.offsetBy(dx: 1, dy: 0) : final
        let image = try image(fault == "empty" ? nil : rect, zoom: 1, margin: fault == "size" ? 1 : 0,
                              feedback: false, fault: fault)
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw RunnerError.assertionFailed("fixture destination")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw RunnerError.assertionFailed("fixture encode") }
        return fault == "truncated" ? (data as Data).dropLast() : data as Data
    }

    static func check() throws {
        try RectanglePixels.verifyPNG(png(CommandLine.arguments.contains("--inject-handle") ? "handle" : ""), palette: palette)
        var positive = 1, negative = 0
        for fault in ["shift", "empty", "size", "truncated", "alpha", "marker", "handle", "guide"] {
            let data = try png(fault)
            do { try RectanglePixels.verifyPNG(data, palette: palette) }
            catch RunnerError.assertionFailed(let reason) {
                let prefix = fault == "size" ? "rectangle bitmap" : (fault == "truncated" ? "save-decode" : "rectangle-png")
                guard reason.hasPrefix(prefix) else { throw RunnerError.assertionFailed("unexpected \(reason)") }
                print("REJECT \(fault) \(reason)")
                negative += 1
                continue
            }
            throw RunnerError.assertionFailed("accepted \(fault)")
        }
        let original = CGRect(x: 300, y: 200, width: 224, height: 144)
        let overlay = try RectangleViewport(selection: original, canvas: nil)
        for rect in [CGRect(x: 16, y: 42, width: 112, height: 52), CGRect(x: 30, y: 54, width: 112, height: 52),
                     CGRect(x: 30, y: 54, width: 158, height: 68), CGRect(x: 30, y: 54, width: 68, height: 36),
                     CGRect(x: 30, y: 54, width: 134, height: 62)] {
            let frame = try image(rect, zoom: 1, margin: 0, feedback: true, quick: true)
            let pixels = try RectanglePixels(frame, area: original)
            if let error = pixels.mismatch(view: overlay, editor: false, cropped: false, mark: rect,
                                           selected: true, palette: palette) {
                throw RunnerError.assertionFailed("quick preview=\(rect) \(error)")
            }
            positive += 1
        }
        for z: CGFloat in [1, 1.5, 2, 2.25, 2.375, 2.625, 4.5] {
            let selection = CGRect(x: 0, y: 0, width: 184, height: 120)
            let area = CGRect(x: 0, y: 0, width: 184*z + 40, height: 120*z + 40)
            let view = try RectangleViewport(selection: selection, canvas: area)
            guard view.point(CGPoint(x: 24, y: 30)) == CGPoint(x: 20+24*z, y: 20+30*z) else {
                throw RunnerError.assertionFailed("viewport \(view)")
            }
            for fault in ["", "empty", "moved", "deselected", "stale", "lost", "leak", "no-guide", "marker", "shift", "extra"] {
                var mark: CGRect? = resized
                if fault == "empty" { mark = nil }
                if fault == "moved" { mark = moved }
                if fault == "" { mark = final }
                var actual = mark
                if fault == "stale" { actual = moved }
                if fault == "shift" { actual = resized.offsetBy(dx: 4, dy: 0) }
                if fault == "extra" { mark = nil }
                let selected = fault != "deselected"
                let image = try image(actual, zoom: z, margin: 20, feedback: selected && fault != "lost", fault: fault)
                let pixels = try RectanglePixels(image, area: area)
                let mismatch = pixels.mismatch(view: view, editor: true, cropped: true, mark: mark,
                                               selected: selected, palette: palette)
                if ["", "empty", "moved", "deselected"].contains(fault) {
                    if let mismatch { throw RunnerError.assertionFailed("zoom=\(z) fault=\(fault) \(mismatch)") }
                    positive += 1
                } else {
                    guard let mismatch else { throw RunnerError.assertionFailed("accepted frame \(fault)") }
                    print("REJECT zoom=\(z) \(fault) \(mismatch)")
                    negative += 1
                }
            }
        }
        // Exercise the same capture bounds as the runner, including a partially
        // visible edge and handle whose center lies outside the wider canvas.
        for (width, height) in [(560, 280), (1000, 630)] {
            let z: CGFloat = width == 560 ? 2 : 59.0 / 12
            let canvas = CGRect(x: 31, y: 47, width: width, height: height)
            let view = try RectangleViewport(selection: CGRect(x: 0, y: 0, width: 184, height: 120), canvas: canvas)
            let area = view.captureArea
            guard view.zoom == z, canvas.contains(area), area.contains(view.frame) else {
                throw RunnerError.assertionFailed("capture bounds zoom=\(z) area=\(area) canvas=\(canvas)")
            }
            let local = area.offsetBy(dx: -canvas.minX, dy: -canvas.minY)
            let backgrounds: [RectanglePixels.RGB] = [.init(red: 218, green: 218, blue: 218),
                                                       .init(red: 36, green: 38, blue: 37)]
            let created = CGRect(x: -24, y: 18, width: 112, height: 52)
            // At 59/12 the earlier -24 edge is entirely outside the canvas.
            let marks = width == 560 ? [moved, created] : [moved]
            for background in backgrounds {
                for mark in marks {
                    for fault in ["", "left-edge", "left-handle"] {
                        let full = try image(mark, zoom: z, margin: 20, feedback: true, fault: fault,
                                             canvasWidth: width, background: background)
                        guard let crop = full.cropping(to: local) else { throw RunnerError.assertionFailed("crop \(local)") }
                        let pixels = try RectanglePixels(crop, area: area)
                        let reason = pixels.mismatch(view: view, editor: true, cropped: true, mark: mark,
                                                     selected: true, palette: palette)
                        let detail = "zoom=\(z) background=\(background) area=\(area) x=\(mark.minX) fault=\(fault)"
                        if fault.isEmpty {
                            if let reason { throw RunnerError.assertionFailed("clean \(detail) \(reason)") }
                            positive += 1
                        } else {
                            guard let reason, reason.hasPrefix("crop-leak=") else {
                                throw RunnerError.assertionFailed("expected crop-leak \(detail) actual=\(reason ?? "accepted")")
                            }
                            print("REJECT \(detail) \(reason)")
                            negative += 1
                        }
                    }
                }
            }
        }
        print("RectangleHistory positive=\(positive) negative=\(negative)")
    }
}
