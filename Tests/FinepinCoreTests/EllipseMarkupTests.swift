import Foundation
import Testing
@testable import FinepinCore

struct EllipseMarkupTests {
    private let bounds = CGRect(x: 40, y: 50, width: 240, height: 100)
    private let ink = ShapeStyle(rgb: ShapeStyle.palette[4], width: 8)

    @Test func settingsAndHistoryKeepRectangleAndEllipseIndependent() throws {
        let suite = "dev.finepin.test.ellipse.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = CaptureStylePreferences(defaults)
        prefs.setWidth(6, for: .rectangle)
        prefs.setColor(3, for: .rectangle)
        var markup = prefs.snapshot()
        markup.tool = .ellipse
        #expect(markup.style == ShapeStyle())
        for value in [9999, 1, 8, 10000, 0] {
            prefs.setWidth(value, for: .circle)
            #expect(prefs.width(.circle) == ((1...9999).contains(value) ? value : 8))
        }
        prefs.setColor(4, for: .circle)
        markup.style = ShapeStyle(width: 102)
        markup.commit(ShapeMark(ellipse: bounds, style: markup.style), replacing: nil)
        markup.style = ink
        let saved = try markup.history()
        var restored = try ShapeMarkup(history: saved, tint: ink.hex)
        #expect(restored.tool == .ellipse && restored.style == ink)
        #expect(restored.marks == [ShapeMark(ellipse: bounds, style: ShapeStyle(width: 102))])
        restored.tool = .rectangle
        #expect(restored.style == ShapeStyle(rgb: ShapeStyle.palette[3], width: 6))
        var fresh = prefs.snapshot()
        fresh.tool = .ellipse
        #expect(fresh.style == ink)
        var next = restored.stylesOnly
        next.tool = .ellipse
        #expect(next.style == ink && next.marks.isEmpty && !next.canUndo)
    }

    @Test func legacyAndMalformedPayloads() throws {
        var document = ShapeMarkup()
        document.style = ink
        document.commit(ShapeMark(rect: bounds, style: ink), replacing: nil)
        let original = try document.history()
        let raw = try JSONSerialization.jsonObject(with: original.encodedAnnotations)
        var payload = try #require(raw as? [String: Any])
        func decode() throws -> ShapeMarkup {
            let history = try AnnotationHandoff.History(revision: 1, undoCount: 1, redoCount: 0,
                                                        encodedAnnotations: JSONSerialization.data(withJSONObject: payload))
            return try ShapeMarkup(history: history, tint: ink.hex)
        }
        payload.removeValue(forKey: "ellipseStyle")
        var old = try decode()
        old.tool = .ellipse
        #expect(old.style == ShapeStyle() && old.marks == document.marks)
        payload["ellipseStyle"] = ["width": 0, "rgb": ink.rgb]
        #expect(throws: AnnotationHandoff.ValidationError.invalidHistory) { try decode() }
        payload.removeValue(forKey: "ellipseStyle")
        var changes = try #require(payload["changes"] as? [[String: Any]])
        var after = try #require(changes.first?["after"] as? [String: Any])
        after["ellipse"] = after["rect"]
        changes[0]["after"] = after
        payload["changes"] = changes
        #expect(throws: AnnotationHandoff.ValidationError.invalidHistory) { try decode() }
    }

    @Test(arguments: [CGFloat(0.5), 1, 2])
    func toleranceAndStacking(scale: CGFloat) throws {
        var markup = ShapeMarkup()
        for width in [1, 2, 4, 8, 9, 20] {
            let stroke = ShapeMark(ellipse: bounds, style: ShapeStyle(width: width))
            markup.commit(stroke, replacing: nil)
            markup.selected = nil
            let distance = max(4 / scale, CGFloat(width) / 2)
            for sign: CGFloat in [-1, 1] {
                let p = CGPoint(x: bounds.midX, y: bounds.minY + sign * distance)
                #expect(markup.hit(at: p, scale: scale) == .move(0))
                #expect(markup.hit(at: CGPoint(x: p.x, y: p.y + sign * 0.01), scale: scale) == nil)
            }
            #expect(markup.hit(at: CGPoint(x: bounds.midX, y: bounds.midY), scale: scale) == nil)
            markup.undo()
        }
        let thin = ShapeStyle(width: 1)
        let nearer = bounds.offsetBy(dx: 0, dy: 1.5)
        for rect in [bounds, nearer] { markup.commit(ShapeMark(ellipse: rect, style: thin), replacing: nil) }
        markup.selected = nil
        #expect(markup.hit(at: .init(x: bounds.midX, y: bounds.minY), scale: scale) == .move(0))
        #expect(markup.hit(at: .init(x: bounds.midX, y: nearer.minY), scale: scale) == .move(1))
    }

    @Test func allHandlesFlipAcrossFixedAnchorAndRespectAspectRatio() throws {
        let mark = ShapeMark(ellipse: bounds, style: ink)
        for handle in RectangleHandle.allCases {
            var markup = ShapeMarkup()
            markup.commit(mark, replacing: nil)
            let moving = handle.point(in: bounds)
            let fixed = CGPoint(x: 2 * bounds.midX - moving.x, y: 2 * bounds.midY - moving.y)
            let other = CGPoint(x: fixed.x + 2 * (fixed.x - moving.x) + 18, y: fixed.y + fixed.y - moving.y)
            var drag = try #require(ShapeGesture(at: moving, scale: 1, markup: &markup, canCreate: true))
            #expect(drag.target == .resize(0, .rectangle(handle)))
            drag.update(to: other, shift: false, markup: markup)
            let free = try #require(drag.preview?.rect)
            drag.update(to: other, shift: true, markup: markup)
            let locked = try #require(drag.preview?.rect)
            switch handle {
            case .top, .bottom: #expect(free.width == bounds.width && locked == free)
            case .left, .right: #expect(free.height == bounds.height && locked == free)
            default: #expect(abs(locked.width / locked.height - 2.4) < 0.000001 && locked != free)
            }
            if moving.x != fixed.x { #expect(handle.point(in: locked).x == fixed.x) }
            if moving.y != fixed.y { #expect(handle.point(in: locked).y == fixed.y) }
            drag.update(to: drag.last, shift: false, markup: markup)
            drag.commit(to: &markup)
            #expect(markup.marks == [ShapeMark(ellipse: free, style: ink)])
            markup.undo()
            #expect(markup.marks == [mark])
            markup.redo()
            #expect(markup.marks.first?.rect == free)
        }
    }

    @Test func moveResizeCropAndHandoffTranslateEveryHistoryEntry() throws {
        let image = MosaicReference.pattern(520, 280)
        var doc = EditorDocument(crop: image)
        doc.markup.tool = .ellipse
        doc.markup.style = ink
        let mark = ShapeMark(ellipse: bounds, style: ink)
        doc.markup.commit(mark, replacing: nil)
        let edge = CGPoint(x: bounds.midX + 72, y: bounds.midY - 40)
        var move = try #require(ShapeGesture(at: edge, scale: 1, markup: &doc.markup, canCreate: true))
        #expect(move.target == .move(0))
        let delta = CGSize(width: 60, height: 30)
        move.update(to: CGPoint(x: edge.x + 60, y: edge.y + 30), shift: false, markup: doc.markup)
        move.commit(to: &doc.markup)
        let shifted = mark.offset(by: delta)
        #expect(doc.markup.marks == [shifted])
        var resize = try #require(ShapeGesture(at: .init(x: 340, y: 180), scale: 1, markup: &doc.markup, canCreate: true))
        resize.update(to: .init(x: 220, y: 130), shift: false, markup: doc.markup)
        resize.commit(to: &doc.markup)
        doc.undo()
        let crop = CGRect(x: 120, y: 50, width: 240, height: 160)
        let cropped = doc.recrop(to: crop)
        #expect(cropped)
        let source = try EditorSource(sessionID: UUID(), image: image, selection: crop, markup: doc.markup)
        var editor = try EditorDocument(source: source, accepted: source.handoff(sourceDismissed: true, destinationFocused: true))
        let translation = CGSize(width: -120, height: -50)
        #expect(editor.markup.marks == [shifted.offset(by: translation)])
        #expect(editor.outputPNG() == doc.outputPNG() && editor.canRedo)
        editor.redo()
        #expect(editor.markup.marks == [ShapeMark(ellipse: CGRect(x: -20, y: 30, width: 120, height: 50), style: ink)])
        editor.undo()
        editor.undo()
        #expect(editor.markup.marks == [mark.offset(by: translation)])
        editor.undo()
        #expect(editor.markup.marks.isEmpty)
    }

    @Test func mosaicHidesEllipseAndItsGuideAfterAddingHighlight() throws {
        let image = MosaicReference.pattern(480, 240)
        let mark = ShapeMark(ellipse: bounds, style: ink)
        let cover = ShapeMark(mosaic: bounds.insetBy(dx: -20, dy: -20), block: 12)
        let bright = ShapeMark(highlight: CGRect(x: 185, y: 20, width: 265, height: 200), style: ShapeStyle(width: 0))
        var doc = EditorDocument(crop: image)
        var mirror = doc
        doc.markup.commit(mark, replacing: nil)
        for layer in [cover, bright] {
            doc.markup.commit(layer, replacing: nil)
            mirror.markup.commit(layer, replacing: nil)
        }
        doc.markup.selected = 0
        #expect(doc.markup.hit(at: bounds.origin, scale: 1) == nil)
        #expect(doc.markup.hit(at: CGPoint(x: bounds.midX, y: bounds.minY), scale: 1) == nil)
        #expect(doc.outputPNG() == mirror.outputPNG())
        let context = MosaicReference.bitmap(480, 240)
        #expect(doc.draw(in: context, selectionScale: 1))
        let pixels = MosaicReference.pixels(try #require(context.makeImage()))
        let expected = MosaicReference.pixels(try #require(mirror.renderedImage()))
        #expect(MosaicReference.differences(pixels, expected) == 0)
        doc.markup.commit(mark, replacing: nil)
        #expect(doc.outputPNG() != mirror.outputPNG())
    }
}
