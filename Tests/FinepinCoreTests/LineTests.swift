import Foundation
import ImageIO
import Testing
@testable import FinepinCore

struct LineTests {
    private let size = CGSize(width: 320, height: 160)
    private let start = CGPoint(x: 30, y: 40)
    private let end = CGPoint(x: 230, y: 40)
    private let blue = ShapeStyle(rgb: ShapeStyle.palette[4], width: 8)

    private func model(_ tool: AnnotationHandoff.Tool = .line) -> ShapeMarkup {
        var markup = ShapeMarkup()
        markup.tool = tool
        markup.style = blue
        return markup
    }

    @Test func straightFromStartToLatestPointInEitherDirection() throws {
        for point in [end, CGPoint(x: 30, y: 128), CGPoint(x: 160, y: 101), CGPoint(x: 6, y: 90),
                      CGPoint(x: 30.5, y: 40), CGPoint(x: 8, y: 0)] {
            var markup = model()
            var gesture = try #require(ShapeGesture(at: start, scale: 0.5, markup: &markup, canCreate: true, imageSize: size))
            let expected = ShapeMark(line: LineGeometry(start: start, end: point), style: blue)
            gesture.update(to: CGPoint(x: 7, y: 120), shift: false, markup: markup)
            markup.style.width = 24
            gesture.update(to: point, shift: false, markup: markup)
            #expect(gesture.preview == expected && !markup.canUndo)
            gesture.commit(to: &markup)
            #expect(markup.marks == [expected] && markup.selected == 0)
            #expect(expected.handles.count == 2)
            #expect(markup.hit(at: start, scale: 0.5) == .resize(0, .endpoint(.start)))
            #expect(markup.hit(at: point, scale: 0.5) == .resize(0, .endpoint(.end)))
        }
    }

    @Test func preserveDirectionAtFirstEdgeAndRecoverFromOvershoot() throws {
        let viewport = EditorViewport(pixels: size, in: CGRect(x: 50, y: 10, width: 160, height: 120))
        let cursor = CGPoint(x: 240, y: 0)
        let outside = viewport.pixel(at: cursor, clamped: false)
        #expect(outside == CGPoint(x: 380, y: 220))
        #expect(viewport.pixel(at: cursor) == CGPoint(x: 320, y: 160))
        for tool in [AnnotationHandoff.Tool.line, .arrow] {
            var markup = model(tool)
            var drag = try #require(ShapeGesture(at: start, scale: viewport.scale, markup: &markup, canCreate: true, imageSize: size))
            drag.update(to: outside, shift: false, markup: markup)
            let clipped = try #require(drag.preview?.shaft)
            #expect(clipped.start == start && clipped.end.y == 160)
            #expect(abs(clipped.end.x - (30 + 350.0 * 2 / 3)) < 0.000001)
            #expect(drag.last == outside)
            drag.update(to: CGPoint(x: 8, y: -80), shift: false, markup: markup)
            let above = try #require(drag.preview?.shaft)
            #expect(above.end.y == 0 && abs(above.end.x - (30 - 22.0 / 3)) < 0.000001)
            drag.update(to: end, shift: false, markup: markup)
            #expect(drag.preview?.shaft == LineGeometry(start: start, end: end))
            drag.update(to: start, shift: false, markup: markup)
            drag.commit(to: &markup)
            #expect(drag.preview == nil && !markup.canUndo)
        }
    }

    @Test func clippingUsesVisibleLengthAndNeverCreatesAnOutwardStrokeOnTheEdge() throws {
        for tool in [AnnotationHandoff.Tool.line, .arrow] {
            for distance: CGFloat in [0, 3, 4] {
                var markup = model(tool)
                let point = CGPoint(x: distance, y: 70)
                var drag = try #require(ShapeGesture(at: point, scale: 0.5, markup: &markup, canCreate: true, imageSize: size))
                drag.update(to: CGPoint(x: -100, y: 70), shift: false, markup: markup)
                drag.commit(to: &markup)
                let visible = tool == .line ? distance > 0 : distance >= 4
                #expect(markup.canUndo == visible)
                if visible { #expect(markup.marks.first?.shaft?.end == CGPoint(x: 0, y: 70)) }
            }
        }
    }

    @Test func coincidentEndpointsKeepRedoAndNewLineForks() throws {
        var markup = model()
        markup.commit(ShapeMark(line: .init(start: start, end: end), style: blue), replacing: nil)
        markup.undo()
        var gesture = try #require(ShapeGesture(at: start, scale: 1, markup: &markup, canCreate: true))
        gesture.commit(to: &markup)
        gesture.update(to: end, shift: false, markup: markup)
        gesture.update(to: start, shift: false, markup: markup)
        gesture.commit(to: &markup)
        #expect(gesture.preview == nil && markup.canRedo && !markup.canUndo)
        markup.redo()
        #expect(markup.marks.count == 1)
        markup.undo()
        gesture.update(to: .zero, shift: false, markup: markup)
        gesture.commit(to: &markup)
        #expect(!markup.canRedo && markup.marks.first?.shaft?.end == .zero)
    }

    @Test(arguments: [CGFloat(0.5), 1, 2])
    func onlyLinesAcceptSubThresholdDrags(scale: CGFloat) throws {
        for tool in [AnnotationHandoff.Tool.line, .arrow] {
            var markup = model(tool)
            var gesture = try #require(ShapeGesture(at: start, scale: scale, markup: &markup, canCreate: true, imageSize: size))
            let tip = CGPoint(x: start.x + 2 / scale, y: start.y)
            gesture.update(to: tip, shift: false, markup: markup)
            gesture.commit(to: &markup)
            #expect(markup.marks.first?.shaft == LineGeometry(start: start, end: tip))
            markup.undo()
            for length: CGFloat in [0, 0.75, 1.99] {
                let point = CGPoint(x: start.x + length / scale, y: start.y)
                gesture.update(to: point, shift: false, markup: markup)
                gesture.commit(to: &markup)
                if length > 0 && tool == .line {
                    #expect(markup.marks.first?.shaft == LineGeometry(start: start, end: point))
                    #expect(markup.hit(at: point, scale: scale) == .resize(0, .endpoint(.end)))
                    #expect(!markup.canRedo)
                    markup.undo()
                } else {
                    #expect(gesture.preview == nil && markup.marks.isEmpty && markup.canRedo)
                }
            }
            if tool == .arrow {
                markup.redo()
                #expect(markup.marks.first?.shaft?.end == tip)
            }
        }
    }

    @Test func missingLinePreferenceAndOldHistoryUseIndependentRedFour() throws {
        let suite = "dev.finepin.test.line.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = CaptureStylePreferences(defaults)
        prefs.setWidth(19, for: .arrow)
        prefs.setColor(3, for: .arrow)
        var old = prefs.snapshot()
        old.tool = .arrow
        let arrow = ShapeMark(arrow: .init(start: start, end: end, width: 19, imageWidth: size.width), style: old.style)
        old.commit(arrow, replacing: nil)
        let history = try old.history()
        var json = try #require(JSONSerialization.jsonObject(with: history.encodedAnnotations) as? [String: Any])
        json.removeValue(forKey: "lineStyle")
        let legacy = try AnnotationHandoff.History(revision: 1, undoCount: 1, redoCount: 0,
                                                   encodedAnnotations: JSONSerialization.data(withJSONObject: json))
        var restored = try ShapeMarkup(history: legacy, tint: old.style.hex)
        #expect(restored.marks == [arrow] && restored.style == old.style)
        old.tool = .line
        restored.tool = .line
        #expect(old.style == ShapeStyle() && restored.style == ShapeStyle())
        #expect(old.style.width == 4 && old.style.rgb == ShapeStyle.palette[0])
        old.style = blue
        var copy = old.stylesOnly
        copy.tool = .line
        #expect(copy.style == blue && !copy.canUndo && copy.marks.isEmpty)
        #expect(prefs.width(.line) == 4 && prefs.width(.arrow) == 19 && prefs.color(.arrow) == 3)
    }

    @Test func reverseArrowAddsOnlyWingsAndUndoesAsOneMark() throws {
        var markup = model()
        for (tool, from, to) in [(AnnotationHandoff.Tool.line, start, end), (.arrow, start, end), (.arrow, end, start)] {
            markup.tool = tool
            markup.style = blue
            var gesture = try #require(ShapeGesture(at: from, scale: 1, markup: &markup, canCreate: true, imageSize: size))
            gesture.update(to: to, shift: false, markup: markup)
            let mark = try #require(gesture.preview)
            #expect(mark.shaft == LineGeometry(start: from, end: to) && mark.style == blue)
            if tool == .arrow {
                guard case .arrow(let arrow) = mark.geometry else { Issue.record("missing arrow"); return }
                #expect(arrow.wings.count == 2)
                #expect(arrow.wings.allSatisfy { (to.x - $0.x) * (to.x - from.x) > 0 })
                #expect(arrow.wings.allSatisfy { arrow.hits($0, radius: 4) && !arrow.line.hits($0, radius: 4) })
            } else if case .arrow = mark.geometry { Issue.record("unexpected wings") }
            gesture.commit(to: &markup)
            #expect(markup.marks == [mark] && !markup.canRedo)
            markup.undo()
            #expect(markup.marks.isEmpty && !markup.canUndo)
        }
    }

    @Test func sharedShaftMovementHitToleranceAndCrop() throws {
        for tool in [AnnotationHandoff.Tool.line, .arrow] {
            var markup = model(tool)
            var create = try #require(ShapeGesture(at: start, scale: 1, markup: &markup, canCreate: true, imageSize: size))
            create.update(to: end, shift: false, markup: markup)
            create.commit(to: &markup)
            let mark = try #require(markup.marks.first)
            #expect(mark.shaft == LineGeometry(start: start, end: end))
            #expect(!mark.hits(.init(x: 80, y: 44.1), tolerance: 4))
            #expect(mark.hits(.init(x: 80, y: 44), tolerance: 4))
            var adjust = try #require(ShapeGesture(at: start, scale: 1, markup: &markup, canCreate: true))
            adjust.update(to: end, shift: false, markup: markup)
            adjust.commit(to: &markup)
            #expect(markup.marks == [mark])
            let past = CGPoint(x: 270, y: 40)
            adjust.update(to: past, shift: false, markup: markup)
            adjust.commit(to: &markup)
            #expect(markup.marks.first?.shaft == LineGeometry(start: past, end: end))
            markup.undo()
            var move = try #require(ShapeGesture(at: .init(x: 100, y: 40), scale: 1, markup: &markup, canCreate: true))
            move.update(to: .init(x: 112, y: 57), shift: false, markup: markup)
            move.commit(to: &markup)
            #expect(markup.marks.first == mark.offset(by: .init(width: 12, height: 17)))
            #expect(!markup.canRedo)
            markup.translateOrigin(by: .init(width: -80, height: 0))
            #expect(markup.marks.first?.hiddenByCrop(.init(width: 40, height: 90)) == false)
            #expect(markup.marks.first?.hiddenByCrop(.init(width: 40, height: 30)) == true)
        }
    }

    @Test func editorHistoryAndCleanNativePixels() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 320, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        let image = try #require(context.makeImage())
        var markup = model()
        markup.commit(ShapeMark(line: LineGeometry(start: start, end: end), style: blue), replacing: nil)
        markup.style = ShapeStyle(rgb: ShapeStyle.palette[3], width: 12)
        markup.commit(ShapeMark(line: LineGeometry(start: end, end: .init(x: 340, y: 90)), style: markup.style), replacing: nil)
        markup.undo()
        let source = try EditorSource(sessionID: UUID(), image: image, markup: markup, scale: 2)
        let handoff = try source.handoff(sourceDismissed: true, destinationFocused: true)
        var doc = try EditorDocument(source: source, accepted: handoff)
        #expect(doc.markup.tool == .line && doc.canRedo && doc.markup.style == markup.style)
        doc.redo()
        #expect(doc.markup.marks.map(\.style) == [blue, markup.style])
        doc.undo()
        doc.markup.selected = 0
        let png = try #require(doc.outputPNG())
        doc.markup.selected = nil
        #expect(doc.outputPNG() == png)
        let encoded = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(encoded, 0, nil))
        #expect(decoded.width == 320 && decoded.height == 160)
        context.draw(decoded, in: CGRect(origin: .zero, size: size))
        let raw = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        func rgb(_ x: Int, _ y: Int) -> Int {
            let i = context.bytesPerRow * y + x * 4
            return (Int(raw[i]) << 16) | (Int(raw[i+1]) << 8) | Int(raw[i+2])
        }
        #expect(rgb(30, 40) == blue.rgb && rgb(230, 40) == blue.rgb)
        #expect((0..<160).filter { rgb(100, $0) == blue.rgb }.count == blue.width)
        #expect(rgb(27, 40) == blue.rgb && rgb(24, 40) == 0xFFFFFF)
        #expect(rgb(200, 50) == 0xFFFFFF)
    }
}
