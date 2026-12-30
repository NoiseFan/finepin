import Foundation
import ImageIO
import Testing
@testable import FinepinCore

struct CaptureStylePreferencesTests {
    private func isolated(_ body: (UserDefaults, CaptureStylePreferences) throws -> Void) throws {
        let suite = "dev.finepin.test.styles.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults, CaptureStylePreferences(defaults))
    }

    @Test func defaultsSurviveMissingAndCorruptIndividualFields() throws {
        try isolated { defaults, preferences in
            #expect(preferences.width(.mosaic) == 16)
            #expect(preferences.width(.rectangle) == 4)
            #expect(preferences.width(.arrow) == 4)
            let tool = CaptureStylePreferences.Tool.arrow
            preferences.setColor(5, for: tool)
            for invalid: Any in [0, 10000, -1, "7", 4.5, true] {
                defaults.set(invalid, forKey: tool.widthKey)
                #expect(preferences.width(tool) == 4 && preferences.color(tool) == 5)
            }
            preferences.setWidth(9999, for: tool)
            for invalid: Any in [-1, 8, "1", false] {
                defaults.set(invalid, forKey: tool.colorKey)
                #expect(preferences.color(tool) == 0 && preferences.width(tool) == 9999)
            }
            preferences.setWidth(1, for: .rectangle)
            preferences.setWidth(4, for: .mosaic)
            preferences.setWidth(3, for: .mosaic)
            preferences.setColor(1, for: .mosaic)
            #expect(preferences.width(.rectangle) == 1 && preferences.width(.mosaic) == 4)
            #expect(defaults.object(forKey: CaptureStylePreferences.Tool.mosaic.colorKey) == nil)
        }
    }

    @Test func originalStylesAndTemporaryEditsSurviveHandoffHistoryAndOutput() throws {
        try isolated { _, preferences in
            preferences.setColor(3, for: .rectangle)
            preferences.setWidth(6, for: .rectangle)
            preferences.setColor(5, for: .arrow)
            preferences.setWidth(9, for: .arrow)
            preferences.setWidth(32, for: .mosaic)
            let rectangle = ShapeStyle(rgb: ShapeStyle.palette[3], width: 6)
            let arrow = ShapeStyle(rgb: ShapeStyle.palette[5], width: 9)
            var markup = preferences.snapshot()
            #expect(markup.style == rectangle)
            markup.commit(ShapeMark(rect: .init(x: 20, y: 20, width: 50, height: 50), style: markup.style), replacing: nil)
            let temporary = ShapeStyle(rgb: ShapeStyle.palette[4], width: 10)
            markup.style = temporary
            markup.tool = .mosaic
            #expect(markup.style.width == 32)
            markup.tool = .arrow
            #expect(markup.style == arrow)
            let line = ArrowGeometry(start: .init(x: 100, y: 50), end: .init(x: 190, y: 50),
                                     width: markup.style.width, imageWidth: 200)
            markup.commit(ShapeMark(arrow: line, style: markup.style), replacing: nil)
            markup.tool = .rectangle
            #expect(markup.style == temporary)
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try #require(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8,
                                                  bytesPerRow: 0, space: space,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
            let image = try #require(context.makeImage())
            let source = try EditorSource(sessionID: UUID(), image: image, markup: markup, scale: 2)
            let handoff = try source.handoff(sourceDismissed: true, destinationFocused: true)
            var doc = try EditorDocument(source: source, accepted: handoff)
            doc.undo()
            #expect(doc.markup.marks.map(\.style) == [rectangle])
            doc.redo()
            #expect(doc.markup.marks.map(\.style) == [rectangle, arrow])
            #expect(doc.markup.style == temporary)
            let png = try #require(doc.outputPNG())
            let encoded = try #require(CGImageSourceCreateWithData(png as CFData, nil))
            let decoded = try #require(CGImageSourceCreateImageAtIndex(encoded, 0, nil))
            #expect(decoded.width == 200 && decoded.height == 100)
            context.draw(decoded, in: CGRect(x: 0, y: 0, width: 200, height: 100))
            let raw = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            func rgb(_ x: Int, _ y: Int) -> Int {
                let i = context.bytesPerRow * y + x * 4
                return (Int(raw[i]) << 16) | (Int(raw[i + 1]) << 8) | Int(raw[i + 2])
            }
            #expect(rgb(45, 20) == rectangle.rgb && rgb(125, 50) == arrow.rgb)
            #expect((10...30).filter { rgb(45, $0) == rectangle.rgb }.count == 6)
            #expect(rgb(45, 45) == 0xFFFFFF)
            for var reused in [markup.stylesOnly, markup.redactionsOnly()] {
                #expect(reused.marks.isEmpty && !reused.canUndo && !reused.canRedo)
                reused.tool = .rectangle
                #expect(reused.style == temporary)
                reused.tool = .arrow
                #expect(reused.style == arrow)
                reused.tool = .mosaic
                #expect(reused.style.width == 32)
            }
            #expect(preferences.snapshot().style == rectangle)
            preferences.setWidth(22, for: .rectangle)
            #expect(preferences.snapshot().style.width == 22 && doc.markup.style == temporary)
        }
    }

    @Test func textDefaultsAreIndependentAndMissingOrInvalidFieldsUseFallbacks() throws {
        try isolated { defaults, preferences in
            preferences.setColor(2, for: .arrow)
            preferences.setWidth(12, for: .arrow)
            var old = preferences.snapshot()
            old.tool = .text
            #expect(old.style == ShapeStyle(width: 24))
            let tool = CaptureStylePreferences.Tool.text
            defaults.set(30, forKey: tool.widthKey)
            defaults.set(3, forKey: tool.colorKey)
            var text = preferences.snapshot()
            text.tool = .text
            #expect(text.style == ShapeStyle(rgb: ShapeStyle.palette[3], width: 30))
            text.style = ShapeStyle(rgb: ShapeStyle.palette[4], width: 36)
            #expect(preferences.width(.text) == 30 && preferences.color(.text) == 3)
            for var copy in [text.stylesOnly, text.redactionsOnly()] {
                copy.tool = .text
                #expect(copy.style == text.style)
            }
            for invalid: Any in [0, 7, 145, "16", 12.5, true] {
                defaults.set(invalid, forKey: tool.widthKey)
                #expect(preferences.width(tool) == 24 && preferences.color(tool) == 3)
            }
            preferences.setWidth(8, for: tool)
            preferences.setWidth(7, for: tool)
            #expect(preferences.width(tool) == 8)
            preferences.setWidth(144, for: tool)
            preferences.setWidth(145, for: tool)
            #expect(preferences.width(tool) == 144)
            #expect(preferences.width(.arrow) == 12 && preferences.color(.arrow) == 2)
        }
    }

    @Test func allPaletteSlotsRoundTripIndependently() throws {
        try isolated { _, preferences in
            for i in ShapeStyle.palette.indices {
                preferences.setColor(i, for: .rectangle)
                preferences.setColor(7 - i, for: .arrow)
                var fresh = preferences.snapshot()
                #expect(fresh.style.rgb == ShapeStyle.palette[i])
                fresh.tool = .arrow
                #expect(fresh.style.rgb == ShapeStyle.palette[7 - i])
            }
        }
    }
}
