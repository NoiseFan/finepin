import Foundation
import ImageIO
import Testing
@testable import FinepinCore

struct StepMarkupTests {
    private typealias Raster = MosaicReference
    private func add(_ point: CGPoint, to doc: inout EditorDocument, comment: String = "") throws {
        let size = doc.size
        let scale = doc.scale
        doc.markup.tool = .stepNumber
        let gesture = try #require(ShapeGesture(at: point, scale: 1 / scale, markup: &doc.markup,
                                                canCreate: true, imageSize: size, captureScale: scale))
        try #require(gesture.placesStep && gesture.commit(to: &doc.markup))
        guard !comment.isEmpty else { return }
        let step = try #require(doc.markup.selectedStep?.step)
        doc.markup.commitText(PendingText(originalID: step.id, origin: point, content: comment,
                                          selection: NSRange(location: 0, length: 0),
                                          style: doc.markup.style, isStep: true), scale: scale)
    }

    private func decode(_ doc: EditorDocument) throws -> CGImage {
        let png = try #require(doc.outputPNG())
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    @Test func bodyTapPlacesDragMovesAndHandleWins() throws {
        var markup = ShapeMarkup()
        let box = CGRect(x: 10, y: 10, width: 180, height: 80)
        markup.commit(ShapeMark(rect: box, style: markup.style), replacing: nil)
        markup.tool = .stepNumber
        let point = CGPoint(x: 46, y: 10)
        let tap = try #require(ShapeGesture(at: point, scale: 1, markup: &markup, canCreate: true))
        #expect(tap.placesStep)
        try #require(tap.commit(to: &markup))
        #expect(markup.marks.count == 2 && markup.selectedStep?.step?.center == point)
        let edge = CGPoint(x: 136, y: 10)
        var move = try #require(ShapeGesture(at: edge, scale: 1, markup: &markup, canCreate: true))
        move.update(to: CGPoint(x: 140, y: 20), shift: false, markup: markup)
        try #require(move.commit(to: &markup))
        let moved = box.offsetBy(dx: 4, dy: 10)
        #expect(markup.marks.count == 2 && markup.marks[0].rect == moved)
        var resize = try #require(ShapeGesture(at: moved.origin, scale: 1, markup: &markup, canCreate: true))
        #expect(!resize.placesStep && resize.target == .resize(0, .rectangle(.topLeft)))
        resize.update(to: .zero, shift: false, markup: markup)
        try #require(resize.commit(to: &markup))
        #expect(markup.marks[0].rect == CGRect(x: 0, y: 0, width: 194, height: 100))
        markup.undo()
        var noOp = try #require(ShapeGesture(at: CGPoint(x: 130, y: 20), scale: 1, markup: &markup, canCreate: true))
        noOp.update(to: .zero, shift: false, markup: markup)
        noOp.update(to: noOp.start, shift: false, markup: markup)
        try #require(noOp.commit(to: &markup))
        #expect(markup.canRedo && markup.marks.count == 2)
    }

    @Test func hiddenHighestStepStillContributesToLegendAndNextAfterHandoff() throws {
        let image = Raster.pattern(500, 170)
        var doc = EditorDocument(crop: image, scale: 2)
        try add(.init(x: 90, y: 80), to: &doc, comment: "A")
        try add(.init(x: 200, y: 80), to: &doc)
        doc.markup.setStepColor(ShapeStyle.palette[4])
        try add(.init(x: 400, y: 80), to: &doc, comment: "C\nend")
        let full = try #require(doc.outputPNG())
        let crop = CGRect(x: 40, y: 40, width: 152, height: 88)
        try #require(doc.recrop(to: crop) == true)
        #expect(doc.markup.selected == nil)
        #expect(!doc.markup.marks[1].hiddenByCrop(doc.size) && doc.markup.marks[2].hiddenByCrop(doc.size))
        let trimmed = try decode(doc)
        #expect(trimmed.width == 152 + 576 && trimmed.height == (42 + 69 + 16) * 2)
        let clean = try #require(doc.renderedImage())
        let left = try #require(trimmed.cropping(to: CGRect(origin: .zero, size: doc.size)))
        #expect(Raster.pixels(left) == Raster.pixels(clean))
        let bytes = Raster.pixels(trimmed)
        #expect(bytes[40 * trimmed.width + 145] == 0xFFF78E00)
        #expect(bytes[142 * trimmed.width + 204] == 0xFFF78E00)
        try #require(doc.recrop(to: CGRect(x: 0, y: 0, width: 500, height: 170)) == true)
        #expect(doc.outputPNG() == full)
        try #require(doc.recrop(to: crop) == true)
        let first = doc.markup.marks[0]
        let moved = first.offset(by: CGSize(width: 21, height: 15))
        doc.markup.commit(moved, replacing: 0)
        doc.undo()
        let source = try EditorSource(sessionID: UUID(), image: image, selection: crop, markup: doc.markup, scale: 2)
        var editor = try EditorDocument(source: source, accepted: source.handoff(sourceDismissed: true, destinationFocused: true))
        #expect(editor.markup.marks == doc.markup.marks && editor.canRedo)
        #expect(editor.markup.style.rgb == ShapeStyle.palette[4])
        editor.redo()
        #expect(editor.markup.marks[0] == moved)
        editor.undo()
        #expect(editor.markup.marks[0] == first)
        try add(.init(x: 110, y: 70), to: &editor)
        #expect(editor.markup.selectedStep?.step?.number == 4 && !editor.canRedo)
        #expect(editor.markup.selectedStep?.style.rgb == ShapeStyle.palette[4])
    }

    @Test func reusableNumberPreservesStackAndRejectsStaleDraft() throws {
        var doc = EditorDocument(crop: Raster.pattern(400, 180))
        for i in 1...3 { try add(.init(x: 60 * i, y: 44), to: &doc, comment: String(i)) }
        let original = doc.markup.marks
        doc.markup.selected = 1
        doc.markup.deleteSelection()
        #expect(doc.markup.nextStepNumber == 4)
        try add(.init(x: 240, y: 44), to: &doc)
        let step = try #require(doc.markup.selectedStep?.step)
        let stale = PendingText(originalID: step.id, origin: step.center, content: "Old", selection: NSRange(),
                                style: doc.markup.style, isStep: true)
        doc.markup.deleteSelection()
        #expect(doc.markup.nextStepNumber == 4)
        doc.undo()
        #expect(doc.markup.nextStepNumber == 5)
        doc.redo()
        try add(.init(x: 300, y: 44), to: &doc)
        doc.markup.commitText(stale, scale: 1)
        #expect(doc.markup.selectedStep?.step?.comment == "")
        for _ in 0..<4 { doc.undo() }
        #expect(doc.markup.marks == original)
        doc.markup.selected = 2
        let id = try #require(doc.markup.selectedStep?.step?.id)
        let draft = PendingText(originalID: id, origin: .zero, content: "3", selection: NSRange(),
                                style: doc.markup.style, isStep: true)
        doc.markup.commitText(draft, scale: 1)
        #expect(doc.canRedo)
        doc.markup.setStepColor(ShapeStyle.palette[7])
        #expect(!doc.canRedo)
        doc.undo()
        #expect(doc.markup.marks == original)
    }

    @Test func mosaicHidesEarlierGlyphsDuringPreviewAndOutput() throws {
        let image = Raster.pattern(300, 120)
        var actual = EditorDocument(crop: image)
        var reference = actual
        let label = TextAnnotation(id: UUID(), origin: CGPoint(x: 30, y: 28), content: "EARLY", scale: 1)
        actual.markup.commit(ShapeMark(text: label, style: ShapeStyle(width: 18)), replacing: nil)
        try add(.init(x: 124, y: 52), to: &actual)
        // Keep the reference sequence aligned without painting its first badge.
        let hidden = StepAnnotation(number: 1, center: CGPoint(x: -100, y: -100), scale: 1)
        reference.markup.commit(ShapeMark(step: hidden, style: ShapeStyle()), replacing: nil)
        #expect(actual.outputPNG() != reference.outputPNG())
        let mask = ShapeMark(mosaic: CGRect(x: 10, y: 10, width: 160, height: 90), block: 8)
        actual.markup.commit(mask, replacing: nil)
        reference.markup.commit(mask, replacing: nil)
        for i in 1...2 {
            let point = CGPoint(x: 120 + 80 * i, y: 60)
            try add(point, to: &actual, comment: String(i))
            try add(point, to: &reference, comment: String(i))
            #expect(actual.outputPNG() == reference.outputPNG())
            let preview = try #require(actual.mosaic.committedPreview(for: actual))
            #expect(preview.width == image.width && preview.height == image.height)
            actual.markup.selected = 1
            let selected = Raster.bitmap(image.width, image.height)
            try #require(actual.draw(in: selected, selectionScale: 1))
            #expect(Raster.pixels(try #require(selected.makeImage())) == Raster.pixels(preview))
        }
    }
}

extension StepMarkupTests {
    @Test func penAndHighlighterShareNumberGesturesHistoryAndOutput() throws {
        for tool in [AnnotationHandoff.Tool.pen, .highlighter] {
            var doc = EditorDocument(crop: Raster.pattern(400, 180))
            doc.markup.tool = tool
            let start = CGPoint(x: 40, y: 60)
            var pen = try #require(ShapeGesture(at: start, scale: 1, markup: &doc.markup, canCreate: true))
            pen.update(to: CGPoint(x: 325, y: 60), shift: false, markup: doc.markup)
            try #require(pen.commit(to: &doc.markup))
            let stroke = try #require(doc.markup.marks.first)
            let ink = try #require(doc.outputPNG())
            try add(.init(x: 120, y: 60), to: &doc, comment: "Keep the stroke")
            let numbered = try #require(doc.outputPNG())
            #expect(ink != numbered)
            let point = CGPoint(x: 250, y: 60)
            var move = try #require(ShapeGesture(at: point, scale: 1, markup: &doc.markup, canCreate: true))
            move.update(to: CGPoint(x: 260, y: 40), shift: false, markup: doc.markup)
            #expect(!move.placesStep && move.target == .move(0))
            try #require(move.commit(to: &doc.markup))
            #expect(doc.markup.marks.first == stroke.offset(by: CGSize(width: 10, height: -20)))
            let moved = try #require(doc.outputPNG())
            #expect(moved != numbered)
            doc.undo()
            #expect(doc.outputPNG() == numbered)
            let source = try EditorSource(sessionID: UUID(), image: doc.image, markup: doc.markup)
            var editor = try EditorDocument(source: source, accepted: source.handoff(sourceDismissed: true, destinationFocused: true))
            editor.redo()
            #expect(editor.outputPNG() == moved)
            for _ in 0..<3 { editor.undo() }
            #expect(editor.outputPNG() == ink && editor.markup.nextStepNumber == 1)
            for _ in 0..<3 { editor.redo() }
            #expect(editor.outputPNG() == moved && editor.markup.nextStepNumber == 2)
        }
    }

    @Test func sessionColorAndDoubleDigitSelectionAreIndependent() throws {
        var doc = EditorDocument(crop: Raster.pattern(400, 400))
        for i in 0..<100 {
            try add(CGPoint(x: 20 + 40 * (i % 10), y: 20 + 40 * (i / 10)), to: &doc)
        }
        #expect(doc.markup.nextStepNumber == 101)
        doc.markup.selected = 98
        for rgb in ShapeStyle.palette {
            doc.markup.setStepColor(rgb)
            #expect(doc.markup.selectedStep?.style.rgb == rgb)
            #expect(doc.markup.marks.last?.style.rgb == ShapeStyle.palette[0])
        }
        doc.markup.tool = .pen
        doc.markup.selected = nil
        doc.markup.tool = .stepNumber
        #expect(doc.markup.style.rgb == 0xFFFFFF)
        var fresh = doc.markup.stylesOnly
        fresh.tool = .stepNumber
        #expect(fresh.style.rgb == 0xFF4A4D && fresh.nextStepNumber == 1 && !fresh.canUndo)
    }
}
