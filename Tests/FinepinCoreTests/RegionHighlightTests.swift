import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import FinepinCore

struct RegionHighlightTests {
    private typealias Raster = MosaicReference
    private let first = CGRect(x: 16, y: 12, width: 48, height: 48)
    private let second = CGRect(x: 40, y: 32, width: 56, height: 48)
    private let clear = ShapeStyle(width: 0)
    private let blue = ShapeStyle(rgb: ShapeStyle.palette[4], width: 6)
    private let green = ShapeStyle(rgb: ShapeStyle.palette[3], width: 8)

    private func pixels(_ doc: EditorDocument, preview: ShapeGesture? = nil,
                        selection: CGFloat? = nil, style: ShapeStyle? = nil) throws -> [UInt32] {
        let target = Raster.bitmap(doc.image.width, doc.image.height)
        try #require(doc.draw(in: target, gesture: preview, selectionScale: selection, stylePreview: style))
        return Raster.pixels(try #require(target.makeImage()))
    }

    private func output(_ doc: EditorDocument) throws -> [UInt32] {
        let png = try #require(doc.outputPNG())
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == doc.image.width && decoded.height == doc.image.height)
        return Raster.pixels(decoded)
    }

    // Compute the expected coverage directly on a CPU grid, independently of
    // the production clipping paths. Alpha is opaque on this source image.
    private func verify(_ doc: EditorDocument, holes: [CGRect], mosaics: [(CGRect, Int)] = [],
                        preview: ShapeGesture? = nil) throws {
        let actual = try pixels(doc, preview: preview)
        let crop = CGRect(origin: doc.offset, size: doc.size)
        let original = Raster.expected(doc.mosaic.image, crop: crop, layers: mosaics)
        let width = doc.image.width
        let mismatch = original.indices.first { index in
            let point = CGPoint(x: Double(index % width) + 0.5, y: Double(index / width) + 0.5)
            let lit = holes.isEmpty || holes.contains { $0.contains(point) }
            if lit { return original[index] != actual[index] }
            for shift in [0, 8, 16] {
                let channel = Int(original[index] >> shift & 255)
                let observed = Int(actual[index] >> shift & 255)
                if abs(observed * 5 - channel * 2) > 5 { return true }
            }
            return actual[index] >> 24 != 255
        }
        #expect(mismatch == nil, "First wrong pixel \(String(describing: mismatch))")
        if preview == nil {
            let png = try output(doc)
            #expect(Raster.differences(png, actual) == 0)
        }
    }

    @Test func unionOverMosaicPreviewHistoryAndCrop() throws {
        let image = Raster.pattern(144, 104)
        var doc = EditorDocument(crop: image)
        let stripe = CGRect(x: 8, y: 4, width: 104, height: 88)
        let mosaic = [(stripe, 12)]
        doc.markup.commit(ShapeMark(mosaic: stripe, block: 12), replacing: nil)
        doc.markup.tool = .regionHighlight
        // Prime the pre-existing committed mosaic cache with an unmasked image.
        try #require(doc.mosaic.committedPreview(for: doc) != nil)
        var holes = [CGRect]()
        for rect in [first, second, CGRect(x: 120, y: 16, width: 20, height: 20)] {
            let start = rect.origin
            var drag = try #require(ShapeGesture(at: start, scale: 1, markup: &doc.markup, canCreate: true))
            #expect(drag.target == .create)
            drag.update(to: CGPoint(x: rect.maxX, y: rect.maxY), shift: false, markup: doc.markup)
            holes.append(rect)
            try verify(doc, holes: holes, mosaics: mosaic, preview: drag)
            try #require(drag.commit(to: &doc.markup))
            try verify(doc, holes: holes, mosaics: mosaic)
        }
        for count in [2, 1, 0] {
            doc.undo()
            try verify(doc, holes: Array(holes.prefix(count)), mosaics: mosaic)
        }
        for count in [1, 2, 3] {
            doc.redo()
            try verify(doc, holes: Array(holes.prefix(count)), mosaics: mosaic)
        }
        #expect(doc.markup.selectedHighlight == nil)
        doc.markup.setHighlightStyle(blue)
        #expect(doc.markup.marks.last?.style == clear)
        #expect(doc.recrop(to: CGRect(x: 32, y: 24, width: 84, height: 64)) == true)
        try verify(doc, holes: holes.map { $0.offsetBy(dx: -32, dy: -24) }, mosaics: mosaic)
        #expect(doc.recrop(to: CGRect(x: 98, y: 50, width: 38, height: 35)) == true)
        try verify(doc, holes: [], mosaics: mosaic)
        #expect(doc.recrop(to: CGRect(x: 0, y: 0, width: 144, height: 104)) == true)
        try verify(doc, holes: holes, mosaics: mosaic)
    }

    @Test func mosaicAndHighlightMovementResizeAndRollback() throws {
        var doc = EditorDocument(crop: Raster.pattern(144, 104))
        doc.markup.tool = .regionHighlight
        let stripe = CGRect(x: 8, y: 4, width: 104, height: 88)
        doc.markup.commit(ShapeMark(mosaic: stripe, block: 8), replacing: nil)
        doc.markup.commit(ShapeMark(highlight: first, style: clear), replacing: nil)
        doc.markup.commit(ShapeMark(highlight: second, style: clear), replacing: nil)
        let original = try output(doc)
        for (index, rect) in [stripe, first].enumerated() {
            for resizing in [false, true] {
                doc.markup.selected = index
                let start = CGPoint(x: rect.maxX, y: resizing ? rect.maxY : rect.minY + 12)
                var drag = try #require(ShapeGesture(at: start, scale: 1, markup: &doc.markup, canCreate: true))
                try #require(drag.target.index == index)
                let moved = resizing
                    ? CGRect(origin: rect.origin, size: CGSize(width: rect.width - 10, height: rect.height - 8))
                    : rect.offsetBy(dx: -10, dy: -8)
                drag.update(to: CGPoint(x: start.x - 10, y: start.y - 8), shift: false, markup: doc.markup)
                #expect(drag.preview?.rect == moved)
                let holes = [index == 1 ? moved : first, second]
                let masks = [(index == 0 ? moved : stripe, 8)]
                try verify(doc, holes: holes, mosaics: masks, preview: drag)
                #expect(try output(doc) == original)
                try #require(drag.commit(to: &doc.markup, source: doc.mosaic))
                try verify(doc, holes: holes, mosaics: masks)
                doc.undo()
                #expect(try output(doc) == original)
                doc.redo()
                try verify(doc, holes: holes, mosaics: masks)
                doc.undo()
            }
        }
    }

    @Test func distantHighlightCannotRevealEarlierTextAndRectangle() throws {
        let image = Raster.pattern(224, 120)
        var actual = EditorDocument(crop: image)
        var reference = EditorDocument(crop: image)
        let text = TextAnnotation(id: UUID(), origin: CGPoint(x: 24, y: 24), content: "TOKEN", scale: 1)
        let rect = CGRect(x: 18, y: 16, width: 110, height: 58)
        actual.markup.commit(ShapeMark(text: text, style: ShapeStyle(width: 20)), replacing: nil)
        actual.markup.commit(ShapeMark(rect: rect, style: blue), replacing: nil)
        let unmasked = try Raster.differences(output(actual), output(reference))
        #expect(unmasked > 1000)
        let mask = ShapeMark(mosaic: CGRect(x: 8, y: 8, width: 136, height: 80), block: 16)
        actual.markup.commit(mask, replacing: nil)
        reference.markup.commit(mask, replacing: nil)
        let masked = try Raster.differences(output(actual), output(reference))
        #expect(masked == 0)
        let distant = ShapeMark(highlight: CGRect(x: 156, y: 50, width: 52, height: 52), style: clear)
        actual.markup.commit(distant, replacing: nil)
        reference.markup.commit(distant, replacing: nil)
        let preview = try Raster.differences(pixels(actual), pixels(reference))
        let png = try Raster.differences(output(actual), output(reference))
        print("Earlier annotations changed \(unmasked) pixels, covered \(masked), with distant highlight preview \(preview), PNG \(png)")
        #expect(preview == 0)
        #expect(png == 0)
        let clean = try output(reference)
        for index in [0, 1] {
            actual.markup.selected = index
            #expect(try Raster.differences(pixels(actual, selection: 1), clean) == 0)
        }
        #expect(actual.markup.handle(at: rect.origin, scale: 1, imageSize: actual.size) == nil)
        #expect(actual.markup.hit(at: rect.origin, scale: 1) == nil)
        #expect(actual.markup.hit(at: CGPoint(x: 35, y: 35), scale: 1) == nil)
        #expect(actual.markup.hit(at: CGPoint(x: 35, y: 35), scale: 1, toolActive: false) == .move(2))
    }

    @Test func redactionSurvivesPreviewHistoryCroppingHandoffAndStaticPin() throws {
        let image = Raster.pattern(224, 120)
        var doc = EditorDocument(crop: image)
        var reference = EditorDocument(crop: image)
        let mask = CGRect(x: 12, y: 12, width: 132, height: 88)
        let secret = TextAnnotation(id: UUID(), origin: CGPoint(x: 24, y: 32), content: "PRIVATE", scale: 1)
        doc.markup.commit(ShapeMark(text: secret, style: ShapeStyle(width: 16)), replacing: nil)
        doc.markup.commit(ShapeMark(rect: CGRect(x: 30, y: 26, width: 88, height: 48), style: blue), replacing: nil)
        let line = LineGeometry(start: CGPoint(x: 22, y: 80), end: CGPoint(x: 132, y: 80))
        doc.markup.commit(ShapeMark(line: line, style: green), replacing: nil)
        let mosaic = ShapeMark(mosaic: mask, block: 12)
        doc.markup.commit(mosaic, replacing: nil)
        reference.markup.commit(mosaic, replacing: nil)
        doc.markup.tool = .regionHighlight
        reference.markup.tool = .regionHighlight
        try #require(doc.mosaic.committedPreview(for: doc) != nil)
        var drag = try #require(ShapeGesture(at: CGPoint(x: 36, y: 36), scale: 1, markup: &doc.markup, canCreate: true))
        try #require(drag.target == .create)
        drag.update(to: CGPoint(x: 170, y: 64), shift: false, markup: doc.markup)
        let draft = try pixels(doc, preview: drag)
        let expectedDraft = try #require(drag.preview)
        reference.markup.commit(expectedDraft, replacing: nil)
        #expect(try Raster.differences(draft, output(reference)) == 0)
        try #require(drag.commit(to: &doc.markup))
        let hidden = try output(doc)
        #expect(Raster.differences(draft, hidden) == 0)
        doc.undo()
        reference.undo()
        #expect(try Raster.differences(output(doc), output(reference)) == 0)
        doc.redo()
        reference.redo()
        #expect(try Raster.differences(output(doc), hidden) == 0)
        // Clip through each edge, then through three sides at once and back.
        for crop in [CGRect(x: 60, y: 0, width: 164, height: 120), CGRect(x: 0, y: 0, width: 82, height: 120),
                     CGRect(x: 0, y: 40, width: 224, height: 80), CGRect(x: 0, y: 0, width: 224, height: 68),
                     CGRect(x: 28, y: 40, width: 86, height: 80), CGRect(x: 0, y: 0, width: 224, height: 120)] {
            try #require(doc.recrop(to: crop) == true)
            try #require(reference.recrop(to: crop) == true)
            let expected = try output(reference)
            #expect(try Raster.differences(pixels(doc), expected) == 0)
            #expect(try Raster.differences(output(doc), expected) == 0)
            let pinned = try #require(PinFrame(doc))
            #expect(Raster.differences(Raster.pixels(pinned.preview), expected) == 0)
            for surface in [AnnotationHandoff.Surface.quickActions, .pin] {
                let source = try EditorSource(sessionID: UUID(), image: image, selection: crop, markup: doc.markup,
                                              mosaic: doc.mosaic, surface: surface)
                let handoff = try source.handoff(sourceDismissed: true, destinationFocused: true)
                let reopened = try EditorDocument(source: source, accepted: handoff)
                #expect(try Raster.differences(output(reopened), expected) == 0)
            }
        }
    }

    @Test func overlappingMosaicsReplaceEarlierPixelsExactlyOnce() throws {
        let image = Raster.pattern(144, 104)
        let a = CGRect(x: 4, y: 6, width: 84, height: 84)
        let b = CGRect(x: 60, y: 4, width: 72, height: 88)
        for (back, front) in [((a, 16), (b, 4)), ((b, 4), (a, 16))] {
            var doc = EditorDocument(crop: image)
            doc.markup.commit(ShapeMark(mosaic: back.0, block: back.1), replacing: nil)
            doc.markup.commit(ShapeMark(highlight: first, style: clear), replacing: nil)
            doc.markup.commit(ShapeMark(highlight: second, style: clear), replacing: nil)
            doc.markup.tool = .mosaic
            doc.markup.style.width = front.1
            // Start at the non-overlapping edge to avoid picking the earlier mark.
            let start = CGPoint(x: front.0 == a ? a.minX : b.maxX, y: front.0.minY)
            let end = CGPoint(x: front.0 == a ? a.maxX : b.minX, y: front.0.maxY)
            var drag = try #require(ShapeGesture(at: start, scale: 1, markup: &doc.markup, canCreate: true))
            try #require(drag.target == .create)
            drag.update(to: end, shift: false, markup: doc.markup)
            let draft = try pixels(doc, preview: drag)
            try #require(drag.commit(to: &doc.markup, source: doc.mosaic))
            try verify(doc, holes: [first, second], mosaics: [back, front])
            let actual = try output(doc)
            #expect(Raster.differences(actual, draft) == 0)
            var lastOnly = EditorDocument(crop: image)
            lastOnly.markup.commit(ShapeMark(highlight: first, style: clear), replacing: nil)
            lastOnly.markup.commit(ShapeMark(highlight: second, style: clear), replacing: nil)
            lastOnly.markup.commit(ShapeMark(mosaic: front.0, block: front.1), replacing: nil)
            let expected = try output(lastOnly)
            let overlap = a.intersection(b)
            let mismatch = actual.indices.first { i in
                overlap.contains(CGPoint(x: i % image.width, y: i / image.width)) && actual[i] != expected[i]
            }
            #expect(mismatch == nil)
            doc.undo()
            try verify(doc, holes: [first, second], mosaics: [back])
            doc.redo()
            #expect(try Raster.differences(output(doc), actual) == 0)
        }
    }

    @Test func exposedTextAndFrontStrokesKeepTheirColorAcrossMaskEdges() throws {
        let image = Raster.pattern(192, 104)
        let text = TextAnnotation(id: UUID(), origin: CGPoint(x: 16, y: 28), content: "MMMMMMMM", scale: 1)
        let character = ShapeMark(text: text, style: ShapeStyle(rgb: 0xFF0000, width: 22))
        let area = CGRect(x: 46, y: 4, width: 68, height: 88)
        let covered = ShapeMark(mosaic: area, block: 16)
        let top = ShapeMark(line: LineGeometry(start: CGPoint(x: 12, y: 68), end: CGPoint(x: 174, y: 68)), style: green)
        let border = ShapeMark(highlight: CGRect(x: 24, y: 20, width: 70, height: 48), style: blue)
        var doc = EditorDocument(crop: image)
        for mark in [character, border, covered, top] { doc.markup.commit(mark, replacing: nil) }
        var without = EditorDocument(crop: image)
        for mark in [ShapeMark(highlight: try #require(border.highlight), style: clear), covered, top] {
            without.markup.commit(mark, replacing: nil)
        }
        var exposed = EditorDocument(crop: image)
        for mark in [character, border, top] { exposed.markup.commit(mark, replacing: nil) }
        let actual = try output(doc)
        let outside = try output(exposed)
        let inside = try output(without)
        let mismatch = actual.indices.first { i in
            let point = CGPoint(x: i % image.width, y: i / image.width)
            return actual[i] != (area.contains(point) ? inside[i] : outside[i])
        }
        #expect(mismatch == nil)
        #expect(actual[68 * image.width + 76] == 0xFF69CF1D)
        #expect(actual[68 * image.width + 141] == 0xFF69CF1D)
        #expect(actual.indices.contains { i in i % image.width < 20 && actual[i] == 0xFF0000FF })
        #expect(actual.indices.contains { i in i % image.width > 115 && actual[i] == 0xFF0000FF })
        doc.markup.selected = 1
        #expect(doc.markup.hit(at: CGPoint(x: 94, y: 20), scale: 1) == nil)
        #expect(doc.markup.hit(at: CGPoint(x: 24, y: 20), scale: 1) == .resize(1, .rectangle(.topLeft)))
        #expect(doc.markup.hit(at: CGPoint(x: 74, y: 68), scale: 1) == .move(3))
        #expect(doc.markup.hit(at: CGPoint(x: 74, y: 40), scale: 1) == nil)
        #expect(doc.markup.hit(at: CGPoint(x: 74, y: 40), scale: 1, toolActive: false) == .move(2))
    }

    @Test func bordersCrossInStackOrderAndControlsStayOffPNG() throws {
        var doc = EditorDocument(crop: Raster.pattern(128, 96))
        let ordinary = CGRect(x: 8, y: 8, width: 100, height: 80)
        let red = ShapeStyle(rgb: 0xFF0000, width: 4)
        doc.markup.commit(ShapeMark(rect: ordinary, style: red), replacing: nil)
        doc.markup.commit(ShapeMark(mosaic: ordinary, block: 12), replacing: nil)
        let standard = try output(doc)
        doc.markup.tool = .regionHighlight
        doc.markup.commit(ShapeMark(highlight: first, style: blue), replacing: nil)
        doc.markup.commit(ShapeMark(highlight: second, style: green), replacing: nil)
        let png = try output(doc)
        func rgb(_ x: Int, _ y: Int) -> Int {
            let value = Int(png[y * 128 + x])
            return (value & 255) << 16 | (value & 0xFF00) | ((value >> 16) & 255)
        }
        #expect(rgb(9, 65) != red.rgb)
        #expect(rgb(7, 65) == red.rgb)
        #expect(rgb(64, 45) == blue.rgb)
        #expect(rgb(64, 32) == green.rgb)
        #expect(try pixels(doc, selection: 1) != png)
        doc.markup.selected = nil
        #expect(try output(doc) == png)
        doc.undo()
        doc.undo()
        #expect(try output(doc) == standard)
    }

    @Test func transferEditTargetAndIndependentUndoBranch() throws {
        var doc = EditorDocument(crop: Raster.pattern(128, 96))
        doc.markup.tool = .regionHighlight
        doc.markup.style = blue
        doc.markup.commit(ShapeMark(highlight: first, style: blue), replacing: nil)
        let crop = CGRect(x: 8, y: 8, width: 116, height: 80)
        #expect(doc.recrop(to: crop) == true)
        let source = try EditorSource(sessionID: UUID(), image: doc.mosaic.image, selection: crop, markup: doc.markup,
                                      mosaic: doc.mosaic)
        let handoff = try source.handoff(sourceDismissed: true, destinationFocused: true)
        var editor = try EditorDocument(source: source, accepted: handoff)
        let moved = first.offsetBy(dx: -8, dy: -8)
        #expect(editor.markup.selectedHighlight?.highlight == moved)
        #expect(try output(editor) == output(doc))
        let color = ShapeStyle(rgb: green.rgb, width: blue.width)
        editor.markup.setHighlightStyle(color)
        let preview = try pixels(editor, style: green)
        editor.markup.setHighlightStyle(green)
        #expect(try output(editor) == preview)
        #expect(try editor.markup.history().undoCount == 3)
        for style in [color, blue] {
            editor.undo()
            #expect(editor.markup.selectedHighlight == ShapeMark(highlight: moved, style: style))
        }
        for style in [color, green] {
            editor.redo()
            #expect(editor.markup.selectedHighlight == ShapeMark(highlight: moved, style: style))
        }
        editor.undo()
        editor.markup.setHighlightStyle(clear)
        #expect(!editor.canRedo)
        editor.markup.tool = .rectangle
        #expect(editor.markup.style == ShapeStyle())
        editor.markup.tool = .regionHighlight
        editor.markup.setHighlightStyle(green)
        #expect(editor.markup.marks.last?.style == clear)
        #expect(editor.markup.stylesOnly.style == ShapeStyle())
        var next = editor.markup.stylesOnly
        next.tool = .regionHighlight
        #expect(next.style == green && next.marks.isEmpty)
    }

    @Test func reverseZeroAndStationaryShiftMatchRectangle() throws {
        let start = CGPoint(x: 112, y: 72)
        let end = CGPoint(x: 32, y: 40)
        var rectangle = ShapeMarkup()
        var highlight = ShapeMarkup()
        highlight.tool = .regionHighlight
        var box = try #require(ShapeGesture(at: start, scale: 1, markup: &rectangle, canCreate: true))
        var lit = try #require(ShapeGesture(at: start, scale: 1, markup: &highlight, canCreate: true))
        for point in [start, CGPoint(x: start.x, y: end.y), CGPoint(x: end.x, y: start.y)] {
            lit.update(to: point, shift: false, markup: highlight)
            #expect(lit.preview == nil)
            try #require(lit.commit(to: &highlight))
            #expect(!highlight.canUndo)
        }
        for shift in [false, true, false] {
            box.update(to: end, shift: shift, markup: rectangle)
            lit.update(to: end, shift: shift, markup: highlight)
            #expect(lit.preview?.highlight == box.preview?.rect)
            #expect(lit.preview?.highlight?.height == (shift ? 80 : 32))
        }
        try #require(lit.commit(to: &highlight))
        var resize = try #require(ShapeGesture(at: end, scale: 1, markup: &highlight, canCreate: true))
        #expect(resize.target == .resize(0, .rectangle(.topLeft)))
        resize.update(to: CGPoint(x: 142, y: 92), shift: false, markup: highlight)
        #expect(resize.preview?.highlight == CGRect(x: 112, y: 72, width: 30, height: 20))
        resize.update(to: resize.last, shift: true, markup: highlight)
        #expect(resize.preview?.highlight == CGRect(x: 112, y: 72, width: 50, height: 20))
        try #require(resize.commit(to: &highlight))
        highlight.undo()
        #expect(highlight.marks.first?.highlight == lit.preview?.highlight)
    }

    @Test func activeToolCannotPickThroughMosaicWithOrWithoutHighlight() throws {
        let line = LineGeometry(start: CGPoint(x: 4, y: 24), end: CGPoint(x: 84, y: 24))
        var markup = ShapeMarkup()
        markup.commit(ShapeMark(line: line, style: ShapeStyle(width: 2)), replacing: nil)
        markup.commit(ShapeMark(mosaic: first, block: 8), replacing: nil)
        markup.selected = nil
        let shared = CGPoint(x: 32, y: 24)
        let near = CGPoint(x: 32, y: 27)
        let edge = CGPoint(x: 20, y: 24)
        #expect(markup.hit(at: shared, scale: 1, toolActive: false) == .move(1))
        let distant = CGRect(x: 98, y: 50, width: 16, height: 16)
        markup.commit(ShapeMark(highlight: distant, style: clear), replacing: nil)
        let crop = CGSize(width: 84, height: 64)
        #expect(markup.hit(at: shared, scale: 1, toolActive: false) == .move(1))
        #expect(markup.hit(at: shared, scale: 1, imageSize: crop, toolActive: false) == .move(1))
        #expect(markup.hit(at: near, scale: 1, toolActive: false) == .move(1))
        #expect(markup.hit(at: near, scale: 1, toolActive: true) == nil)
        #expect(markup.hit(at: shared, scale: 1, toolActive: true) == nil)
        #expect(markup.hit(at: edge, scale: 1, toolActive: true) == .move(1))
        #expect(markup.hit(at: CGPoint(x: 14, y: 24), scale: 1) == .move(0))
        let newMark = try #require(ShapeGesture(at: shared, scale: 1, markup: &markup, canCreate: true))
        #expect(newMark.target == .create)
        markup.selected = 1
        let handle = CGPoint(x: 16, y: 36)
        #expect(markup.hit(at: handle, scale: 1) == .resize(1, .rectangle(.left)))
        markup.undo()
        #expect(markup.hit(at: shared, scale: 1, toolActive: false) == .move(1))
        markup.selected = nil
        #expect(markup.hit(at: shared, scale: 1) == nil)
        markup.commit(ShapeMark(line: line, style: green), replacing: nil)
        #expect(markup.hit(at: shared, scale: 1) == .move(2))
        #expect(markup.hit(at: shared, scale: 1, toolActive: false) == .move(2))
    }

    @Test func defaultsBoundariesOldPayloadAndEdgeHitTesting() throws {
        let suite = "dev.finepin.highlight.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = CaptureStylePreferences(defaults)
        #expect(prefs.width(.regionHighlight) == 0)
        prefs.setWidth(9999, for: .regionHighlight)
        prefs.setWidth(10000, for: .regionHighlight)
        prefs.setWidth(-1, for: .regionHighlight)
        prefs.setColor(4, for: .regionHighlight)
        var markup = prefs.snapshot()
        #expect(markup.style == ShapeStyle())
        markup.tool = .regionHighlight
        #expect(markup.style == ShapeStyle(rgb: blue.rgb, width: 9999))
        #expect(ShapeMark(highlight: first, style: markup.style).valid)
        #expect(!ShapeMark(highlight: first, style: ShapeStyle(width: 10000)).valid)
        #expect(!ShapeMark(rect: first, style: clear).valid)
        let mark = ShapeMark(highlight: first, style: clear)
        markup.commit(mark, replacing: nil)
        markup.selected = nil
        #expect(mark.handles.count == 8)
        for zoom in [CGFloat(0.5), 1, 2] {
            let edge = CGPoint(x: first.minX - 6 / zoom, y: first.midY)
            let miss = CGPoint(x: edge.x - 0.1, y: edge.y)
            #expect(markup.hit(at: edge, scale: zoom) == .move(0))
            #expect(markup.hit(at: miss, scale: zoom) == nil)
            let inside = CGPoint(x: first.midX, y: first.midY)
            #expect(markup.hit(at: inside, scale: zoom) == nil)
            #expect(markup.hit(at: inside, scale: zoom, toolActive: false) == .move(0))
        }
        let old = Data(#"{"changes":[],"style":{"rgb":16711680,"width":4},"tool":"rectangle"}"#.utf8)
        let legacy = try AnnotationHandoff.History(revision: 0, undoCount: 0, redoCount: 0, encodedAnnotations: old)
        var restored = try ShapeMarkup(history: legacy, tint: "#FF0000")
        restored.tool = .regionHighlight
        #expect(restored.style == clear)
    }
}
