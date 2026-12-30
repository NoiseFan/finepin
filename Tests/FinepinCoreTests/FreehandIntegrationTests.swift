import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import FinepinCore

struct FreehandIntegrationTests {
    private let size = CGSize(width: 160, height: 120)
    private let red = ShapeStyle(rgb: 0xFF4A4D, width: 4)
    private let yellow = ShapeStyle(rgb: 0xFFD64B, width: 20)
    private let tools: [AnnotationHandoff.Tool] = [.pen, .highlighter]
    private let u = [CGPoint(x: 20, y: 25), CGPoint(x: 20, y: 85),
                     CGPoint(x: 130, y: 85), CGPoint(x: 130, y: 25)]

    private func bitmap(_ size: CGSize) throws -> CGContext {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 4 * Int(size.width), space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    private func image() throws -> CGImage {
        let target = try bitmap(size)
        target.setFillColor(gray: 1, alpha: 1)
        target.fill(CGRect(origin: .zero, size: size))
        return try #require(target.makeImage())
    }

    private func pixels(_ doc: EditorDocument, preview: ShapeGesture? = nil, scale: CGFloat? = nil,
                        output: Bool = false) throws -> [UInt8] {
        let target = try bitmap(doc.size)
        if output {
            let png = try #require(doc.outputPNG())
            let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            try #require(image.width == target.width && image.height == target.height)
            target.draw(image, in: CGRect(origin: .zero, size: doc.size))
        } else {
            try #require(doc.draw(in: target, gesture: preview, selectionScale: scale))
        }
        let data = try #require(target.data)
        return Array(UnsafeRawBufferPointer(start: data, count: target.bytesPerRow * target.height))
    }

    private func drag(_ points: [CGPoint], markup: inout ShapeMarkup, scale: CGFloat = 1) throws -> ShapeGesture {
        let start = try #require(points.first)
        var motion = try #require(ShapeGesture(at: start, scale: scale, markup: &markup, canCreate: true, imageSize: size))
        for (index, point) in points.dropFirst().enumerated() {
            motion.update(to: point, shift: index.isMultiple(of: 2), markup: markup)
            motion.update(to: point, shift: !index.isMultiple(of: 2), markup: markup)
        }
        return motion
    }

    private func samples(_ mark: ShapeMark?) throws -> [CGPoint] {
        guard case .freehand(let stroke) = mark?.geometry else { throw AnnotationHandoff.ValidationError.invalidHistory }
        return stroke.points
    }

    @Test func loopShiftClickJitterAndRedoBranches() throws {
        for tool in tools {
            var markup = ShapeMarkup()
            markup.tool = tool
            let loop = u + [u[0]]
            let gesture = try drag(loop, markup: &markup)
            #expect(try samples(gesture.preview) == loop)
            try #require(gesture.commit(to: &markup))
            let original = try #require(markup.marks.first)
            #expect(original.handles.isEmpty)
            #expect(original.style == (tool == .pen ? red : yellow))
            #expect(try markup.history().undoCount == 1)
            markup.undo()
            let click = try drag([u[0], u[0]], markup: &markup)
            let jitter = try drag([u[0], CGPoint(x: 22, y: 26)], markup: &markup, scale: 0.5)
            for empty in [click, jitter] {
                #expect(empty.preview == nil)
                try #require(empty.commit(to: &markup))
                #expect(markup.canRedo && markup.marks.isEmpty)
            }
            markup.redo()
            #expect(markup.marks == [original])
            markup.undo()
            let fresh = try drag(u, markup: &markup)
            try #require(fresh.commit(to: &markup))
            #expect(!markup.canRedo && markup.marks.count == 1)
        }
    }

    @Test func visibleStrokeWinsOverNearbyToleranceAtAnyScale() throws {
        for scale in [CGFloat(0.5), 1, 2] {
            var markup = ShapeMarkup()
            markup.tool = .pen
            markup.style.width = 1
            for y in [CGFloat(25), 25 + 3 / scale] {
                var stroke = FreehandGeometry(.pen, at: CGPoint(x: 10, y: y))
                stroke.append(CGPoint(x: 110, y: y))
                markup.commit(ShapeMark(freehand: stroke, style: markup.style), replacing: nil)
            }
            #expect(markup.hit(at: CGPoint(x: 30, y: 25), scale: scale) == .move(0))
            #expect(markup.hit(at: CGPoint(x: 30, y: 25 + 1.5 / scale), scale: scale) == .move(1))
            #expect(markup.hit(at: CGPoint(x: 30, y: 25 + 7 / scale), scale: scale) == .move(1))
            #expect(markup.hit(at: CGPoint(x: 30, y: 25 + 7.01 / scale), scale: scale) == nil)
        }
    }

    @Test func uShapeMovesAsOneCommandAndTransfersRedoAfterCrop() throws {
        for tool in tools {
            var doc = EditorDocument(crop: try image())
            doc.markup.tool = tool
            let first = try drag(u, markup: &doc.markup)
            let preview = try pixels(doc, preview: first)
            try #require(first.commit(to: &doc.markup))
            #expect(try pixels(doc, output: true) == preview)
            let initial = try #require(doc.markup.marks.first)
            let center = CGPoint(x: 68, y: 53)
            #expect(doc.markup.hit(at: center, scale: 1, imageSize: size) == nil)
            let hollow = try drag([center, CGPoint(x: 110, y: 67)], markup: &doc.markup)
            #expect(hollow.target == .create)
            let grab = CGPoint(x: 21, y: 50)
            let destination = CGPoint(x: 30.25, y: 45.125)
            let move = try drag([grab, CGPoint(x: 124, y: 44), destination], markup: &doc.markup)
            #expect(move.target == .move(0))
            let translated = try pixels(doc, preview: move)
            try #require(move.commit(to: &doc.markup))
            #expect(try doc.markup.history().undoCount == 2)
            #expect(doc.markup.marks.first == initial.offset(by: CGSize(width: 9.25, height: -4.875)))
            #expect(try pixels(doc, output: true) == translated)
            doc.undo()
            let back = try drag([grab, destination, grab], markup: &doc.markup)
            try #require(back.commit(to: &doc.markup))
            #expect(doc.canRedo && doc.markup.marks == [initial])
            let blank = CGRect(x: 40, y: 35, width: 50, height: 20)
            try #require(doc.recrop(to: blank) == true)
            #expect(doc.markup.selected == nil)
            try #require(doc.recrop(to: CGRect(origin: .zero, size: size)) == true)
            #expect(try pixels(doc, output: true) == preview)
            let crop = CGRect(x: 15, y: 26, width: 130, height: 80)
            try #require(doc.recrop(to: crop) == true)
            let source = try EditorSource(sessionID: UUID(), image: doc.mosaic.image, selection: crop,
                                          markup: doc.markup, scale: 2, mosaic: doc.mosaic)
            let payload = try source.handoff(sourceDismissed: true, destinationFocused: true)
            var editor = try EditorDocument(source: source, accepted: payload)
            #expect(editor.markup.tool == tool && editor.canRedo)
            editor.redo()
            #expect(editor.markup.marks.first == initial.offset(by: CGSize(width: -5.75, height: -30.875)))
            editor.undo()
            #expect(editor.markup.marks == doc.markup.marks)
        }
    }

    @Test func clippedExcursionReturnsWithoutAnInventedEdgeStroke() throws {
        for tool in tools {
            var doc = EditorDocument(crop: try image())
            doc.markup.tool = tool
            let points = [CGPoint(x: 110, y: 15), CGPoint(x: 215, y: 15), CGPoint(x: 215, y: 95), CGPoint(x: 110, y: 95)]
            let gesture = try drag(points, markup: &doc.markup)
            #expect(gesture.needsUnclampedPointer)
            try #require(gesture.commit(to: &doc.markup))
            #expect(try samples(doc.markup.marks.first) == points)
            let output = try pixels(doc, output: true)
            #expect(output[4 * (160 * 55 + 159) + 2] == 255)
            #expect(output[4 * (160 * 15 + 159) + 2] < 255)
            #expect(output[4 * (160 * 95 + 159) + 2] < 255)
        }
    }
}

extension FreehandIntegrationTests {
    @Test func laterMosaicConcealsEarlierStrokeAcrossHighlightMoveAndReplay() throws {
        for tool in tools {
            var reference = EditorDocument(crop: try image())
            var actual = reference
            actual.markup.tool = tool
            let first = try drag(u, markup: &actual.markup)
            try #require(first.commit(to: &actual.markup))
            #expect(try pixels(actual) != pixels(reference))
            let cover = ShapeMark(mosaic: CGRect(x: 4, y: 10, width: 145, height: 97), block: 12)
            let light = ShapeMark(highlight: CGRect(x: 143, y: 9, width: 13, height: 20), style: ShapeStyle(width: 0))
            for mark in [cover, light] {
                actual.markup.commit(mark, replacing: nil)
                reference.markup.commit(mark, replacing: nil)
                #expect(try pixels(actual) == pixels(reference))
                #expect(try pixels(actual, output: true) == pixels(reference, output: true))
                #expect(actual.markup.hit(at: CGPoint(x: 20, y: 43), scale: 1, imageSize: size) == nil)
            }
            let moved = light.offset(by: CGSize(width: -127, height: 30))
            actual.markup.commit(moved, replacing: 2)
            reference.markup.commit(moved, replacing: 1)
            #expect(try pixels(actual, output: true) == pixels(reference, output: true))
            let later = try drag([CGPoint(x: 20, y: 75), CGPoint(x: 100, y: 75)], markup: &actual.markup)
            #expect(later.target == .create)
            let preview = try pixels(actual, preview: later)
            try #require(later.commit(to: &actual.markup))
            #expect(try pixels(actual, output: true) == preview)
            #expect(try pixels(reference, output: true) != preview)
            actual.undo()
            #expect(try pixels(actual, output: true) == pixels(reference, output: true))
            actual.redo()
            #expect(try pixels(actual, output: true) == preview)
        }
    }

    @Test func colorPickerUpdatesOnlyDashedBoxAndFutureMarks() throws {
        for tool in tools {
            var doc = EditorDocument(crop: try image())
            doc.markup.tool = tool
            let gesture = try drag(u, markup: &doc.markup)
            try #require(gesture.commit(to: &doc.markup))
            let original = try #require(doc.markup.marks.first)
            let clean = try pixels(doc, output: true)
            let selected = try pixels(doc, scale: 1)
            #expect(selected != clean)
            doc.markup.style.rgb = ShapeStyle.palette[4]
            #expect(doc.markup.marks.first == original && doc.markup.selected == 0)
            #expect(try pixels(doc, output: true) == clean)
            #expect(try pixels(doc, scale: 1) != selected)
            let next = try drag([CGPoint(x: 44, y: 51), CGPoint(x: 98, y: 51)], markup: &doc.markup)
            #expect(next.preview?.style.rgb == ShapeStyle.palette[4])
        }
    }

    @Test func independentDefaultsAndStyleSnapshotSurviveHistory() throws {
        let domain = "org.finepin.r5d." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let prefs = CaptureStylePreferences(defaults)
        #expect(prefs.width(.pen) == 4 && prefs.color(.pen) == 0)
        #expect(prefs.width(.highlighter) == 20 && prefs.color(.highlighter) == 2)
        prefs.setWidth(5, for: .highlighter)
        prefs.setWidth(4, for: .highlighter)
        prefs.setWidth(9999, for: .pen)
        prefs.setWidth(10000, for: .pen)
        prefs.setColor(4, for: .pen)
        prefs.setColor(1, for: .highlighter)
        var markup = prefs.snapshot()
        markup.tool = .pen
        #expect(markup.style == ShapeStyle(rgb: ShapeStyle.palette[4], width: 9999))
        markup.style = red
        markup.tool = .highlighter
        #expect(markup.style == ShapeStyle(rgb: ShapeStyle.palette[1], width: 5))
        markup.style = yellow
        var handoff = try ShapeMarkup(history: markup.history(), tint: markup.style.hex)
        #expect(handoff.tool == .highlighter && handoff.style == yellow)
        handoff.tool = .pen
        #expect(handoff.style == red)
        var fresh = prefs.snapshot()
        fresh.tool = .pen
        #expect(fresh.style.width == 9999)
        fresh.tool = .highlighter
        #expect(fresh.style.width == 5)
    }
}

extension FreehandIntegrationTests {
    @Test func roundedGuideCornersFollowThePaintedDashesAtEachZoom() {
        let box = CGRect(x: 10, y: 12, width: 101, height: 68)
        for scale in [CGFloat(0.5), 1, 2] {
            let unit = 1 / scale
            let painted = ShapeMark.guide(in: box, unit: unit)
                .copy(dashingWithPhase: 0, lengths: [3 * unit, 2 * unit])
                .copy(strokingWithWidth: unit, lineCap: .butt, lineJoin: .miter, miterLimit: 10)
            var missed: [CGPoint] = []
            var visible = 0
            var gaps = 0
            for left in [false, true] {
                for top in [false, true] {
                    for angle in stride(from: 0.05, through: 1.55, by: 0.05) {
                        let x = (2 - 2 * cos(angle)) * unit
                        let y = (2 - 2 * sin(angle)) * unit
                        let sample = CGPoint(x: left ? box.minX + x : box.maxX - x,
                                             y: top ? box.minY + y : box.maxY - y)
                        let expected = painted.contains(sample)
                        if expected { visible += 1 } else { gaps += 1 }
                        if ShapeMark.hitsGuide(in: box, at: sample, scale: scale) != expected { missed.append(sample) }
                    }
                }
            }
            #expect(gaps > 0 && visible > 0)
            #expect(missed.isEmpty, "Scale \(scale) misclassified \(missed.count) corner samples")
        }
    }

    @Test func selectedDashedBoxIsBelowPaintAndToleranceAndAboveBlankSpace() throws {
        for tool in tools {
            var markup = ShapeMarkup()
            markup.tool = tool
            let motion = try drag(u, markup: &markup)
            try #require(motion.commit(to: &markup))
            let mark = try #require(markup.marks.first)
            let box = try #require(mark.rect)
            let candidates = (40...100).map { CGPoint(x: CGFloat($0) + 0.25, y: box.minY) }
            let dash = try #require(candidates.first { ShapeMark.hitsGuide(in: box, at: $0, scale: 1) })
            let gap = try #require(candidates.first { !ShapeMark.hitsGuide(in: box, at: $0, scale: 1) })
            #expect(markup.hit(at: gap, scale: 1, imageSize: size) == nil)
            #expect(markup.hit(at: dash, scale: 1, imageSize: size) == .move(0))
            markup.selected = nil
            #expect(markup.hit(at: dash, scale: 1, imageSize: size) == nil)
            for dy in [CGFloat.zero, 3] {
                let line = LineGeometry(start: CGPoint(x: 25, y: dash.y + dy), end: CGPoint(x: 125, y: dash.y + dy))
                markup.commit(ShapeMark(line: line, style: ShapeStyle(width: 1)), replacing: nil)
                markup.selected = 0
                #expect(markup.hit(at: dash, scale: 1, imageSize: size) == .move(1))
                markup.undo()
            }
            let cover = CGRect(x: 25, y: 0, width: 100, height: 40)
            markup.commit(ShapeMark(mosaic: cover, block: 12), replacing: nil)
            markup.selected = 0
            #expect(markup.hit(at: dash, scale: 1, imageSize: size) == nil)
        }
    }
}

extension FreehandIntegrationTests {
    @Test func mixedHistoryKeepsLegacyStylesAndRejectsInvalidHighlighterWidths() throws {
        var model = ShapeMarkup()
        let oval = ShapeMark(ellipse: CGRect(x: 33, y: 30, width: 19, height: 40), style: red)
        model.commit(oval, replacing: nil)
        let original = try model.history()
        let raw = try JSONSerialization.jsonObject(with: original.encodedAnnotations)
        var payload = try #require(raw as? [String: Any])
        func decode() throws -> ShapeMarkup {
            let json = try JSONSerialization.data(withJSONObject: payload)
            let history = try AnnotationHandoff.History(revision: 1, undoCount: 1, redoCount: 0, encodedAnnotations: json)
            return try ShapeMarkup(history: history, tint: red.hex)
        }
        payload.removeValue(forKey: "penStyle")
        payload.removeValue(forKey: "highlighterStyle")
        var previous = try decode()
        previous.tool = .pen
        #expect(previous.style == red && previous.marks == [oval])
        previous.tool = .highlighter
        #expect(previous.style == yellow)
        for width in [4, 10_000] {
            payload["highlighterStyle"] = ["width": width, "rgb": yellow.rgb]
            #expect(throws: AnnotationHandoff.ValidationError.invalidHistory) { try decode() }
        }
        let motion = try drag(u, markup: &previous)
        try #require(motion.commit(to: &previous))
        previous.undo()
        var editor = try ShapeMarkup(history: previous.history(), tint: yellow.hex)
        #expect(editor.marks == [oval] && editor.canRedo)
        editor.redo()
        #expect(editor.marks.first == oval && editor.marks.last?.style == yellow)
        #expect(try samples(editor.marks.last) == u)
        editor.deleteSelection()
        #expect(editor.marks == [oval])
        editor.undo()
        #expect(try samples(editor.marks.last) == u)
    }
}
