import Foundation
import ImageIO
import Testing
@testable import FinepinCore

private let presets = [0xFF4A4D, 0xFF9349, 0xFFD64B, 0x1DCF69, 0x008EF7, 0xDD3AE8, 0x000000, 0xFFFFFF]
private let prior = [0xFF3B30, 0xFF9500, 0xFFCC00, 0x34C759, 0x007AFF, 0xAF52DE]

struct ShapePaletteTests {
    @Test func newColorsAndMissingHistoricalFieldsAreIndependent() throws {
        #expect(ShapeStyle.palette == presets)
        var fresh = ShapeMarkup()
        for tool in [AnnotationHandoff.Tool.rectangle, .arrow, .text] {
            fresh.tool = tool
            #expect(fresh.style.rgb == 0xFF4A4D)
        }
        let rects = try JSONEncoder().encode([CGRect(x: 4, y: 4, width: 24, height: 22)])
        for data in [Data(), rects] {
            let count = data.isEmpty ? 0 : 1
            let history = try AnnotationHandoff.History(revision: UInt64(count), undoCount: count,
                                                        redoCount: 0, encodedAnnotations: data)
            var old = try ShapeMarkup(history: history, tint: "#987654")
            #expect(old.style.rgb == 0x987654)
            if !data.isEmpty { #expect(old.marks.first?.style == ShapeStyle(rgb: 0x987654, width: 3)) }
            old.tool = .arrow
            #expect(old.style == ShapeStyle(rgb: 0xFF3B30, width: 4))
            old.tool = .text
            #expect(old.style == ShapeStyle(rgb: 0xFF3B30, width: 24))
        }
        fresh.tool = .mosaic
        let restored = try ShapeMarkup(history: fresh.history(), tint: "#FF3B30")
        #expect(restored.style == ShapeStyle(rgb: 0xFF3B30, width: 16))
    }

    @Test(arguments: prior + presets + [0x356ABC])
    func exactColorsSurviveDraftHistoryAndHandoff(rgb: Int) throws {
        let image = MosaicReference.pattern(160, 96)
        var doc = EditorDocument(crop: image)
        doc.markup.style = ShapeStyle(rgb: rgb, width: 6)
        doc.append(CGRect(x: 10, y: 12, width: 36, height: 40))
        doc.markup.style.width = 8
        #expect(doc.markup.style.rgb == rgb)
        let next = rgb == presets[4] ? presets[1] : presets[4]
        doc.markup.style.rgb = next
        doc.append(CGRect(x: 70, y: 12, width: 36, height: 40))
        let both = try #require(doc.renderedImage())
        #expect(doc.markup.marks.map(\.style.rgb) == [rgb, next])
        doc.undo()
        #expect(doc.markup.marks.map(\.style.rgb) == [rgb] && doc.canRedo)
        doc.markup.tool = .arrow
        doc.markup.style.rgb = rgb
        doc.markup.tool = .text
        doc.markup.style = ShapeStyle(rgb: rgb, width: 24)
        let draft = PendingText(originalID: nil, origin: CGPoint(x: 16, y: 54), content: "Draft",
                                selection: NSRange(location: 2, length: 0), style: doc.markup.style)
        let source = try EditorSource(sessionID: UUID(), image: image, markup: doc.markup, draft: draft)
        let handoff = try source.handoff(sourceDismissed: true, destinationFocused: true)
        var editor = try EditorDocument(source: source, accepted: handoff)
        #expect(editor.handoff?.draft?.style.colorHex == draft.style.hex)
        #expect(editor.markup.style == draft.style)
        editor.markup.tool = .arrow
        #expect(editor.markup.style.rgb == rgb)
        editor.markup.tool = .rectangle
        #expect(editor.markup.style == ShapeStyle(rgb: next, width: 8))
        editor.redo()
        #expect(editor.markup.marks.map(\.style.rgb) == [rgb, next])
        let redone = try #require(editor.renderedImage())
        #expect(MosaicReference.pixels(redone) == MosaicReference.pixels(both))
        let png = try #require(editor.outputPNG())
        let reader = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(reader, 0, nil))
        #expect(decoded.width == image.width && decoded.height == image.height)
        #expect(MosaicReference.pixels(decoded) == MosaicReference.pixels(both))
        let bitmap = MosaicReference.bitmap(160, 96)
        bitmap.draw(decoded, in: CGRect(x: 0, y: 0, width: 160, height: 96))
        for (x, expected) in [(10, rgb), (70, next)] {
            let p = bitmap.data!.advanced(by: bitmap.bytesPerRow * 24 + x * 4).assumingMemoryBound(to: UInt8.self)
            #expect(Int(p[0]) << 16 | Int(p[1]) << 8 | Int(p[2]) == expected)
        }
    }
}
