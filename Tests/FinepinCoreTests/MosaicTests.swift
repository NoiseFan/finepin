import CoreGraphics
import Foundation
import Testing
@testable import FinepinCore

struct MosaicTests {
    typealias Reference = MosaicReference
    let a = CGRect(x: 16, y: 16, width: 56, height: 32)
    let b = CGRect(x: 40, y: 32, width: 56, height: 32)
    let crop = CGRect(x: 16, y: 16, width: 96, height: 64)

    private func check(_ doc: EditorDocument, _ layers: [(CGRect, Int)], gesture: ShapeGesture? = nil) throws {
        let crop = CGRect(origin: doc.offset, size: doc.size)
        let expected = Reference.expected(doc.mosaic.image, crop: crop, layers: layers)
        let target = Reference.bitmap(doc.image.width, doc.image.height)
        #expect(doc.draw(in: target, gesture: gesture))
        let preview = Reference.pixels(try #require(target.makeImage()))
        #expect(Reference.differences(preview, expected) == 0)
        if gesture == nil {
            let actual = Reference.pixels(try #require(doc.renderedImage()))
            #expect(Reference.differences(actual, expected) == 0)
        }
    }

    @Test func nativeSamplingOddEvenPartialCellsAndTransparency() throws {
        let image = Reference.pattern(69, 67, transparent: true)
        let bounds = CGRect(x: 0, y: 0, width: 69, height: 67)
        for block in [4, 5, 15, 16, 17, 24, 63, 64] {
            var doc = EditorDocument(crop: image)
            doc.markup.commit(ShapeMark(mosaic: bounds, block: block), replacing: nil)
            try check(doc, [(bounds, block)])
        }
        var doc = EditorDocument(crop: image)
        doc.markup.commit(ShapeMark(rect: CGRect(x: 2, y: 2, width: 8, height: 8), style: ShapeStyle()), replacing: nil)
        doc.markup.commit(ShapeMark(mosaic: bounds, block: 16), replacing: nil)
        let output = Reference.pixels(try #require(doc.renderedImage()))
        #expect(output[2 * 69 + 2] == 0)
        try check(doc, [(bounds, 16)])
    }

    @Test func bothOrdersIncludeExclusiveIntersectionAndBackgroundDuringDragAndReplay() throws {
        for reversed in [false, true] {
            let layers = reversed ? [(b, 4), (a, 16)] : [(a, 16), (b, 4)]
            let image = Reference.pattern()
            var doc = EditorDocument(crop: image)
            doc.markup.tool = .mosaic
            #expect(doc.recrop(to: crop) == true)
            for (i, layer) in layers.enumerated() {
                let (rect, block) = layer
                doc.markup.style.width = block
                let local = rect.offsetBy(dx: -crop.minX, dy: -crop.minY)
                let start = CGPoint(x: local.maxX, y: local.maxY)
                var gesture = try #require(ShapeGesture(at: start, scale: 1, markup: &doc.markup, canCreate: true,
                                                         imageSize: doc.size))
                doc.markup.style.width = 35
                gesture.update(to: local.origin, shift: false, markup: doc.markup)
                #expect(gesture.preview?.style.width == block)
                try check(doc, Array(layers.prefix(i + 1)), gesture: gesture)
                try check(doc, Array(layers.prefix(i)))
                #expect(gesture.commit(to: &doc.markup, source: doc.mosaic))
                try check(doc, Array(layers.prefix(i + 1)))
            }
            let expected = Reference.expected(image, crop: crop, layers: layers)
            #expect(Reference.differences(expected, Reference.expected(image, crop: crop, layers: layers.reversed())) > 450)
            doc.undo()
            try check(doc, [layers[0]])
            doc.redo()
            try check(doc, layers)
        }
    }

    @Test func recropTranslateHiddenMarksTransferUndoRedoAndContinueSampling() throws {
        let image = Reference.pattern()
        let original = CGRect(x: 16, y: 8, width: 96, height: 80)
        let narrow = CGRect(x: 21, y: 8, width: 91, height: 80)
        let tiny = CGRect(x: 17, y: 56, width: 3, height: 16)
        var doc = EditorDocument(crop: image, scale: 2)
        doc.markup.tool = .mosaic
        doc.markup.commit(ShapeMark(mosaic: a, block: 16), replacing: nil)
        doc.markup.commit(ShapeMark(mosaic: tiny, block: 24), replacing: nil)
        for rect in [original, narrow, original, original.offsetBy(dx: 5, dy: 3)] {
            #expect(doc.recrop(to: rect) == true)
            try check(doc, [(a, 16), (tiny, 24)])
            if rect == narrow {
                let edge = CGPoint(x: 1, y: 56)
                #expect(doc.markup.hit(at: edge, scale: 1, imageSize: doc.size) == nil)
                let target = Reference.bitmap(91, 80)
                #expect(doc.draw(in: target, selectionScale: 1))
                let actual = Reference.pixels(try #require(target.makeImage()))
                let expected = Reference.expected(image, crop: narrow, layers: [(a, 16)])
                #expect(Reference.differences(actual, expected) == 0)
            }
        }
        doc.undo()
        doc.markup.style.width = 24
        #expect(doc.recrop(to: narrow) == true)
        let source = try EditorSource(sessionID: UUID(), image: image, selection: narrow,
                                      markup: doc.markup, scale: 2, mosaic: doc.mosaic)
        let payload = try source.handoff(sourceDismissed: true, destinationFocused: true)
        var imported = try EditorDocument(source: source, accepted: payload)
        #expect(imported.markup.style.width == 24 && imported.markup.tool == .mosaic)
        #expect(imported.mosaic === doc.mosaic)
        try check(imported, [(a, 16)])
        imported.undo()
        try check(imported, [])
        imported.redo()
        imported.redo()
        try check(imported, [(a, 16), (tiny, 24)])
        let next = CGRect(x: 24, y: 32, width: 64, height: 22)
        imported.markup.commit(ShapeMark(mosaic: next.offsetBy(dx: -21, dy: -8), block: 16), replacing: nil)
        try check(imported, [(a, 16), (tiny, 24), (next, 16)])
    }
}

extension MosaicTests {
    @Test func clippingThresholdsHistoryAndToolStyleIsolation() throws {
        for scale: CGFloat in [1, 0.5] {
            var model = ShapeMarkup()
            model.tool = .mosaic
            #expect(model.style.width == 16)
            model.style.width = 70
            #expect(model.style.width == 64)
            model.style.width = 1
            #expect(model.style.width == 4)
            model.tool = .rectangle
            #expect(model.style == ShapeStyle())
            model.tool = .mosaic
            #expect(model.style.width == 4)
            let size = CGSize(width: 20, height: 10)
            let image = Reference.pattern(20, 10)
            let source = MosaicSource(image: image)
            model.commit(ShapeMark(mosaic: a, block: 16), replacing: nil)
            model.undo()
            let start = CGPoint(x: 0.9, y: 0.9)
            var drag = try #require(ShapeGesture(at: start, scale: scale, markup: &model, canCreate: true,
                                                 imageSize: size))
            for point in [start, CGPoint(x: 0.9, y: 8), CGPoint(x: 4, y: 0.9)] {
                drag.update(to: point, shift: false, markup: model)
                #expect(drag.preview == nil)
                drag.commit(to: &model, source: source)
                #expect(model.canRedo)
            }
            drag.update(to: CGPoint(x: 55, y: 12), shift: false, markup: model)
            #expect(drag.preview?.rect == CGRect(origin: .zero, size: size))
            drag.update(to: CGPoint(x: 0.1, y: 0.1), shift: false, markup: model)
            #expect(drag.preview?.rect == CGRect(x: 0, y: 0, width: 1, height: 1))
            drag.commit(to: &model, source: source)
            #expect(!model.canRedo && model.marks.count == 1)
            var doc = EditorDocument(crop: image, mosaic: source)
            doc.markup = model
            try check(doc, [(CGRect(x: 0, y: 0, width: 1, height: 1), 4)])
        }
    }

    @Test func resizeMoveDeleteAndHitPriorityAreZoomIndependent() throws {
        let image = Reference.pattern()
        var doc = EditorDocument(crop: image)
        doc.markup.tool = .mosaic
        doc.markup.commit(ShapeMark(mosaic: a, block: 16), replacing: nil)
        let center = CGPoint(x: a.midX, y: a.midY)
        #expect(doc.markup.hit(at: center, scale: 1) == nil)
        #expect(doc.markup.hit(at: center, scale: 1, toolActive: false) == .move(0))
        #expect(doc.markup.hit(at: CGPoint(x: 24, y: 13), scale: 2) == .move(0))
        #expect(doc.markup.hit(at: CGPoint(x: 24, y: 12), scale: 2) == nil)
        for handle in RectangleHandle.allCases {
            let start = handle.point(in: a)
            var drag = try #require(ShapeGesture(at: start, scale: 1, markup: &doc.markup, canCreate: true))
            #expect(drag.target == .resize(0, .rectangle(handle)))
            drag.update(to: CGPoint(x: start.x + 4, y: start.y + 4), shift: false, markup: doc.markup)
            drag.commit(to: &doc.markup, source: doc.mosaic)
            let expected = handle.resized(a, delta: CGSize(width: 4, height: 4), constrained: false)
            try check(doc, [(expected, 16)])
            doc.undo()
        }
        var motion = try #require(ShapeGesture(at: center, scale: 1, markup: &doc.markup, canCreate: false, toolActive: false))
        motion.update(to: CGPoint(x: center.x + 5, y: center.y + 3), shift: false, markup: doc.markup)
        motion.commit(to: &doc.markup, source: doc.mosaic)
        try check(doc, [(a.offsetBy(dx: 5, dy: 3), 16)])
        doc.markup.deleteSelection()
        try check(doc, [])
        doc.undo()
        try check(doc, [(a.offsetBy(dx: 5, dy: 3), 16)])
        let anchored = RectangleHandle.right.resized(a, delta: CGSize(width: -100, height: 0),
                                                      constrained: false, allowFlip: false)
        #expect(anchored.width == 1 && anchored.minX == a.minX)
    }

    @Test func mixedStackRebasesTextAndArrowAndPlacesRedBehindAndBlueAbove() throws {
        let image = Reference.pattern()
        var doc = EditorDocument(crop: image)
        let red = ShapeMark(rect: CGRect(x: 6, y: 24, width: 106, height: 50), style: ShapeStyle(rgb: 0xFF0000))
        let blue = ShapeMark(rect: CGRect(x: 6, y: 40, width: 106, height: 50), style: ShapeStyle(rgb: 0x0000FF))
        let mosaic = ShapeMark(mosaic: a, block: 16)
        let arrow = ShapeMark(arrow: ArrowGeometry(start: a.origin, end: b.origin, width: 4, imageWidth: 137), style: ShapeStyle())
        let text = ShapeMark(text: TextAnnotation(id: UUID(), origin: CGPoint(x: 40, y: 13), content: "ABC", scale: 1),
                             style: ShapeStyle(width: 24))
        for mark in [red, mosaic, blue, arrow, text] { doc.markup.commit(mark, replacing: nil) }
        doc.undo()
        doc.undo()
        let pixels = Reference.pixels(try #require(doc.renderedImage()))
        let native = Reference.expected(image, crop: CGRect(origin: .zero, size: doc.size), layers: [(a,16)])
        #expect(pixels[24 * 137 + 10] == 0xFF0000FF)
        #expect(pixels[24 * 137 + 40] == native[24 * 137 + 40])
        #expect(pixels[40 * 137 + 40] == 0xFFFF0000)
        #expect(doc.recrop(to: crop) == true)
        doc.redo()
        doc.redo()
        #expect(doc.markup.marks.last?.text?.origin == CGPoint(x: 24, y: -3))
        guard case .arrow(let moved) = doc.markup.marks[3].geometry else { Issue.record("arrow lost"); return }
        #expect(moved.start == .zero && moved.end == CGPoint(x: 24, y: 16))
        #expect(doc.recrop(to: CGRect(x: 0, y: 0, width: 137, height: 103)) == true)
        #expect(doc.markup.marks == [red, mosaic, blue, arrow, text])
    }

    @Test func renderFailurePreservesRedoAndRejectsExportUntilRetry() throws {
        let image = Reference.pattern()
        var fail = true
        let source = MosaicSource(image: image) { image, size in
            fail ? nil : MosaicSource.sample(image, block: size)
        }
        var doc = EditorDocument(crop: image, mosaic: source)
        doc.markup.tool = .mosaic
        doc.markup.commit(ShapeMark(mosaic: b, block: 16), replacing: nil)
        doc.undo()
        var drag = try #require(ShapeGesture(at: a.origin, scale: 1, markup: &doc.markup, canCreate: true))
        drag.update(to: CGPoint(x: a.maxX, y: a.maxY), shift: false, markup: doc.markup)
        #expect(!drag.commit(to: &doc.markup, source: source))
        #expect(doc.canRedo && !doc.canUndo)
        doc.redo()
        #expect(doc.renderedImage() == nil)
        let target = Reference.bitmap(image.width, image.height)
        #expect(!doc.draw(in: target))
        #expect(Reference.pixels(try #require(target.makeImage()))[40 * 137 + 55] == 0xFF000000)
        #expect(doc.canUndo && doc.markup.marks.count == 1)
        fail = false
        try check(doc, [(b, 16)])
    }

    @Test func previewCacheInvalidationEvictionAndIndependentExport() throws {
        let image = Reference.pattern(128, 96)
        var sizes = [Int]()
        let capacity = 128 * 96 * 4
        let source = MosaicSource(image: image, capacity: capacity) { image, size in
            sizes.append(size)
            return MosaicSource.sample(image, block: size)
        }
        var doc = EditorDocument(crop: image, mosaic: source)
        doc.markup.commit(ShapeMark(mosaic: a, block: 16), replacing: nil)
        let first = try #require(source.committedPreview(for: doc))
        #expect(source.committedPreview(for: doc) === first)
        doc.markup.commit(ShapeMark(mosaic: b, block: 4), replacing: nil)
        #expect(source.committedPreview(for: doc) !== first)
        #expect(source.byteCount <= capacity)
        doc.undo()
        try check(doc, [(a, 16)])
        #expect(sizes == [16, 4, 16])
        #expect(doc.recrop(to: crop) == true)
        let next = try #require(source.committedPreview(for: doc))
        #expect(next.width == 96 && next.height == 64)
        doc.redo()
        try check(doc, [(a, 16), (b, 4)])
        doc.undo()
        doc.markup.commit(ShapeMark(mosaic: b.offsetBy(dx: -16, dy: -16), block: 17), replacing: nil)
        #expect(!doc.canRedo)
        try check(doc, [(a, 16), (b, 17)])
    }
}

extension MosaicTests {
    @Test func invalidMosaicSizesCoordinatesAndConflictingPayloadsAreRejected() throws {
        for mark in [ShapeMark(mosaic: a, block: 3), ShapeMark(mosaic: a, block: 65),
                     ShapeMark(mosaic: a.offsetBy(dx: 0.5, dy: 0), block: 16)] {
            #expect(!mark.valid)
        }
        var model = ShapeMarkup()
        model.tool = .mosaic
        model.commit(ShapeMark(mosaic: a, block: 16), replacing: nil)
        let good = try model.history()
        let json = String(decoding: good.encodedAnnotations, as: UTF8.self)
        for bad in [json.replacingOccurrences(of: "\"mosaicBlock\":16", with: "\"mosaicBlock\":999"),
                    json.replacingOccurrences(of: "\"mosaic\":", with: "\"rect\":null,\"mosaic\":")] {
            #expect(bad != json)
            let invalid = try AnnotationHandoff.History(revision: good.revision, undoCount: 1, redoCount: 0,
                                                        encodedAnnotations: Data(bad.utf8))
            #expect(throws: AnnotationHandoff.ValidationError.invalidHistory) {
                try ShapeMarkup(history: invalid, tint: "#FF3B30")
            }
        }
    }

    @Test func rasterOnlyRejectsTruncationAndTrailingData() {
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10])
        #expect(ScreenshotFile.rasterOnlyPNG(png) == nil)
        #expect(ScreenshotFile.rasterOnlyPNG(png + Data(repeating: 255, count: 16)) == nil)
        func chunk(_ tag: String) -> Data {
            Data(repeating: 0, count: 4) + Data(tag.utf8) + Data(repeating: 0, count: 4)
        }
        let frame = png + chunk("IHDR") + chunk("IDAT") + chunk("IEND")
        #expect(ScreenshotFile.rasterOnlyPNG(frame + chunk("tEXt")) == nil)
        #expect(ScreenshotFile.rasterOnlyPNG(png + chunk("IHDR") + chunk("tEXt") + chunk("eXIf")
                                             + chunk("IDAT") + chunk("IEND")) == frame)
    }
}

extension MosaicTests {
    @Test func hiddenSelectionCannotDeleteOrReappearFromHistoryOrHandoff() throws {
        let image = Reference.pattern(256, 144)
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let narrow = CGRect(x: 128, y: 0, width: 128, height: 144)
        let marks = [
            ShapeMark(mosaic: a, block: 16),
            ShapeMark(rect: a, style: ShapeStyle()),
            ShapeMark(arrow: ArrowGeometry(start: a.origin, end: b.origin, width: 4, imageWidth: 256), style: ShapeStyle()),
            ShapeMark(text: TextAnnotation(id: UUID(), origin: a.origin, content: "ABC", scale: 1),
                      style: ShapeStyle(width: 16))
        ]
        for mark in marks {
            var doc = EditorDocument(crop: image)
            doc.markup.commit(mark, replacing: nil)
            doc.markup.commit(mark.offset(by: CGSize(width: 2, height: 2)), replacing: 0)
            doc.undo()
            #expect(doc.markup.selected == 0 && doc.canRedo)
            #expect(doc.recrop(to: narrow) == true)
            #expect(doc.markup.selected == nil)
            doc.markup.deleteSelection()
            try #require(doc.markup.marks.count == 1 && doc.canRedo)
            doc.redo()
            #expect(doc.markup.selected == nil)
            doc.undo()
            #expect(doc.markup.selected == nil)
            let transferred = try EditorSource(sessionID: UUID(), image: image, selection: narrow, markup: doc.markup)
            var editor = try EditorDocument(source: transferred,
                                            accepted: transferred.handoff(sourceDismissed: true, destinationFocused: true))
            editor.redo()
            #expect(editor.markup.selected == nil)
            editor.undo()
            #expect(editor.markup.selected == nil)
            editor.markup.deleteSelection()
            #expect(editor.markup.marks.count == 1 && editor.canRedo)
            #expect(doc.recrop(to: full) == true)
            #expect(doc.markup.marks == [mark] && doc.markup.selected == nil && doc.canRedo)
            doc.markup.selected = 0
            doc.markup.deleteSelection()
            #expect(doc.markup.marks.isEmpty && !doc.canRedo)
        }
    }

    @Test func sizeOnlyCropHidesEnclosingHollowShapeAndMissedDiagonal() throws {
        let image = Reference.pattern(256, 144)
        let clip = CGRect(x: 0, y: 0, width: 40, height: 40)
        let diagonal = ArrowGeometry(start: CGPoint(x: 5, y: 120), end: CGPoint(x: 200, y: 5), width: 4, imageWidth: 256)
        for mark in [ShapeMark(rect: CGRect(x: -12, y: -12, width: 100, height: 110), style: ShapeStyle()),
                     ShapeMark(arrow: diagonal, style: ShapeStyle()), ShapeMark(mosaic: b, block: 16)] {
            var doc = EditorDocument(crop: image)
            doc.markup.commit(mark, replacing: nil)
            #expect(doc.markup.selected == 0)
            #expect(doc.recrop(to: clip) == true)
            #expect(doc.markup.selected == nil)
            doc.markup.deleteSelection()
            #expect(doc.markup.marks == [mark])
        }
    }
}
