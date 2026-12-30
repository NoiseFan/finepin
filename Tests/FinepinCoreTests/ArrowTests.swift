import Foundation
import Testing
@testable import FinepinCore

struct ArrowTests {
    let start = CGPoint(x: 30, y: 50)
    let tip = CGPoint(x: 130, y: 50)

    private func arrow(_ a: CGPoint, _ b: CGPoint, width: Int = 4) -> ArrowGeometry {
        ArrowGeometry(start: a, end: b, width: width, imageWidth: 256)
    }

    private func sample() -> ShapeMarkup {
        var model = ShapeMarkup()
        model.tool = .arrow
        model.commit(ShapeMark(arrow: arrow(start, tip), style: model.style), replacing: nil)
        return model
    }

    @Test func bothWingsAndShaftUseTheActualStrokeThenPointTolerance() {
        var model = sample()
        model.selected = nil
        for wing in arrow(start, tip).wings {
            #expect(abs(wing.y - tip.y) > 8)
            #expect(model.hit(at: wing, scale: 1) == .move(0))
        }
        #expect(model.hit(at: CGPoint(x: 75, y: 54), scale: 1) == .move(0))
        #expect(model.hit(at: CGPoint(x: 75, y: 54), scale: 2) == nil)
        #expect(model.hit(at: CGPoint(x: 75, y: 58), scale: 0.5) == .move(0))
        #expect(model.hit(at: CGPoint(x: 75, y: 59), scale: 0.5) == nil)
        #expect(arrow(start, tip, width: 20).hits(CGPoint(x: 36, y: 60), radius: 10))
        #expect(!arrow(start, tip, width: 20).hits(CGPoint(x: 36, y: 61), radius: 10))
        let short = arrow(start, CGPoint(x: 31, y: 50), width: 20)
        #expect(short.wings.allSatisfy { $0.x >= start.x && $0.x < short.end.x })
    }

    @Test func endpointsCanCrossAndCoincidencePreservesRedo() throws {
        for (moving, other) in [(start, tip), (tip, start)] {
            var model = sample()
            let original = model.marks[0]
            var drag = try #require(ShapeGesture(at: moving, scale: 1, markup: &model, canCreate: true))
            let flipped = CGPoint(x: 2 * other.x - moving.x, y: other.y + 13)
            drag.update(to: flipped, shift: true, markup: model)
            drag.commit(to: &model)
            let expected = moving == start ? arrow(flipped, other) : arrow(other, flipped)
            #expect(model.marks[0].geometry == .arrow(expected))
            model.undo()
            var overlap = try #require(ShapeGesture(at: moving, scale: 1, markup: &model, canCreate: true))
            overlap.update(to: other, shift: false, markup: model)
            overlap.commit(to: &model)
            #expect(model.marks == [original] && model.canRedo)
            model.redo()
            #expect(model.marks[0].geometry == .arrow(expected))
        }
    }

    @Test func mixedToolsKeepStackPositionsAndIndependentStylesAcrossHandoff() throws {
        var model = sample()
        model.style = ShapeStyle(rgb: 0x007AFF, width: 6)
        model.tool = .rectangle
        #expect(model.style == ShapeStyle())
        model.style = ShapeStyle(rgb: 0xFF9500, width: 3)
        let box = ShapeMark(rect: CGRect(x: 60, y: 50, width: 30, height: 30), style: model.style)
        model.commit(box, replacing: nil)
        model.selected = nil
        #expect(model.hit(at: CGPoint(x: 78, y: 50), scale: 1) == .move(1))
        #expect(model.hit(at: CGPoint(x: 78, y: 48), scale: 1) == .move(0))
        var drag = try #require(ShapeGesture(at: CGPoint(x: 40, y: 50), scale: 1, markup: &model, canCreate: true))
        drag.update(to: CGPoint(x: 62, y: 65), shift: false, markup: model)
        drag.commit(to: &model)
        #expect(model.marks.count == 2 && model.marks[1] == box)
        #expect(model.marks[0].geometry == .arrow(arrow(CGPoint(x: 52, y: 65), CGPoint(x: 152, y: 65))))
        model.undo()
        model.tool = .arrow
        var restored = try ShapeMarkup(history: model.history(), tint: model.style.hex)
        #expect(restored.style == ShapeStyle(rgb: 0x007AFF, width: 6))
        #expect(restored.tool == .arrow && restored.canRedo && restored.selected == 0)
        restored.redo()
        #expect(restored.marks[0].style == ShapeStyle() && restored.marks[1] == box)
        restored.deleteSelection()
        #expect(restored.marks == [box])
        restored.undo()
        #expect(restored.marks.count == 2 && restored.marks[1] == box)
        restored.tool = .rectangle
        #expect(restored.style == box.style)
        restored.commit(ShapeMark(rect: CGRect(x: 5, y: 5, width: 10, height: 10), style: restored.style), replacing: nil)
        #expect(!restored.canRedo)
    }

    @Test func creationPreservesDirectionRegardlessOfShiftAndNoOpAddsNothing() throws {
        var model = ShapeMarkup()
        model.tool = .arrow
        var drag = try #require(ShapeGesture(at: tip, scale: 1, markup: &model, canCreate: true, imageSize: CGSize(width: 256, height: 144)))
        drag.update(to: tip, shift: false, markup: model)
        drag.commit(to: &model)
        #expect(!model.canUndo)
        let point = CGPoint(x: 48, y: 97)
        drag.update(to: point, shift: true, markup: model)
        drag.commit(to: &model)
        #expect(model.marks[0].geometry == .arrow(arrow(tip, point)))
    }

    @Test func originalRectanglePayloadDecodesWithoutAnArrowStyle() throws {
        let data = Data(#"{"changes":[{"index":0,"after":{"rect":[[4,9],[30,40]],"style":{"rgb":16726832,"width":4}}}],"selected":0,"style":{"rgb":16726832,"width":4}}"#.utf8)
        let old = try AnnotationHandoff.History(revision: 1, undoCount: 1, redoCount: 0, encodedAnnotations: data)
        var restored = try ShapeMarkup(history: old, tint: "#FF3B30")
        #expect(restored.tool == .rectangle && restored.marks.first?.rect == CGRect(x: 4, y: 9, width: 30, height: 40))
        restored.tool = .arrow
        #expect(restored.style == ShapeStyle(rgb: 0xFF3B30, width: 4))
        restored.tool = .text
        #expect(restored.style == ShapeStyle(rgb: 0xFF3B30, width: 24))
    }
}
