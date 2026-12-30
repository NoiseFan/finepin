import AppKit
import CoreText

/// A legend is part of the final output only. It must never resize the canvas,
/// the committed mosaic preview or the editable image passed between surfaces.
enum StepLegend {
    typealias Entry = (step: StepAnnotation, style: ShapeStyle)
    private static let width: CGFloat = 288
    private static let top: CGFloat = 21
    private static let left: CGFloat = 23
    private static let gap: CGFloat = 16
    private static let lineHeight: CGFloat = 23

    private struct Row {
        let entry: Entry
        let lines: [CTLine]
        let badgeWidth: CGFloat

        init?(_ entry: Entry, font: NSFont) {
            self.entry = entry
            badgeWidth = StepBadge.width(for: entry.step.number)
            let textWidth = 205 - (badgeWidth - StepBadge.diameter)
            let text = entry.step.comment.replacingOccurrences(of: "\r\n", with: "\n")
            var lines = [CTLine]()
            for paragraph in text.components(separatedBy: .newlines) {
                let string = NSAttributedString(string: paragraph, attributes: [
                    .font: font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 30 / 255, alpha: 1)
                ])
                let typesetter = CTTypesetterCreateWithAttributedString(string)
                var offset = 0
                repeat {
                    let length = CTTypesetterSuggestLineBreak(typesetter, offset, textWidth)
                    guard length > 0 || string.length == 0 else { return nil }
                    lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: length)))
                    offset += length
                } while offset < string.length
            }
            self.lines = lines
        }

        func draw(top: CGFloat, baseline: CGFloat, in context: CGContext) {
            let center = CGPoint(x: left + badgeWidth / 2, y: top + lineHeight / 2)
            StepBadge.draw(entry.step.number, style: entry.style, at: center, scale: 1, in: context)
            context.saveGState()
            defer { context.restoreGState() }
            context.translateBy(x: left + badgeWidth + 11, y: top + baseline)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            for (i, line) in lines.enumerated() {
                context.textPosition = CGPoint(x: 0, y: -CGFloat(i) * lineHeight)
                CTLineDraw(line, context)
            }
        }
    }

    static func appending(to image: CGImage, entries: [Entry], scale: CGFloat) -> CGImage? {
        let notes = entries.filter { !$0.step.comment.isEmpty }.sorted { $0.step.number < $1.step.number }
        guard !notes.isEmpty else { return image }
        let font = NSFont.systemFont(ofSize: 16, weight: .medium)
        let baseline = ((lineHeight + font.ascender + font.descender) / 2).rounded()
        var rows = [Row]()
        var height = 2 * top - gap
        for entry in notes {
            guard let row = Row(entry, font: font) else { return nil }
            rows.append(row)
            height += CGFloat(row.lines.count) * lineHeight + gap
        }
        guard let column = Int(exactly: (width * scale).rounded()), column > 0,
              let content = Int(exactly: ceil(height * scale)), content > 0,
              column <= Int.max - image.width else { return nil }
        let w = image.width + column
        let h = max(image.height, content)
        guard w <= Int.max / h / 4, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // Copy the original alpha as well as its pixels. Only the extension is white.
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: h - image.height, width: image.width, height: image.height))
        context.setBlendMode(.normal)
        context.clip(to: CGRect(x: image.width, y: 0, width: column, height: h))
        context.translateBy(x: CGFloat(image.width), y: CGFloat(h))
        context.scaleBy(x: scale, y: -scale)
        var y = top
        for row in rows {
            row.draw(top: y, baseline: baseline, in: context)
            y += CGFloat(row.lines.count) * lineHeight + gap
        }
        return context.makeImage()
    }
}
