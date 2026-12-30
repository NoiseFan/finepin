import Foundation
import Testing
@testable import FinepinCore

struct RectangleMarkupTests {
    let rect = CGRect(x: 20, y: 40, width: 100, height: 60)

    private func marked() -> RectangleMarkup {
        var model = RectangleMarkup()
        model.commit(RectangleMark(rect: rect, style: model.style), replacing: nil)
        return model
    }

    @Test func hollowInteriorAndDevicePointHitTolerance() {
        var model = marked()
        #expect(model.hit(at: CGPoint(x: 70, y: 70), scale: 1) == nil)
        #expect(model.hit(at: CGPoint(x: 20, y: 40), scale: 1) == .resize(0, .topLeft))
        model.selected = nil
        #expect(model.hit(at: CGPoint(x: 50, y: 36), scale: 1) == .move(0))
        #expect(model.hit(at: CGPoint(x: 50, y: 36), scale: 2) == nil)
        #expect(model.hit(at: CGPoint(x: 50, y: 32), scale: 0.5) == .move(0))
        model.commit(RectangleMark(rect: rect.offsetBy(dx: 0, dy: 4), style: RectangleStyle(width: 1)), replacing: nil)
        model.selected = nil
        #expect(model.hit(at: CGPoint(x: 50, y: 40), scale: 1) == .move(0))
        #expect(model.hit(at: CGPoint(x: 50, y: 44), scale: 1) == .move(1))
    }

    @Test func eightHandlesPreserveTheirOppositeAnchorAndFlip() {
        for handle in RectangleHandle.allCases {
            let moving = handle.point(in: rect)
            let fixed = CGPoint(x: 2 * rect.midX - moving.x, y: 2 * rect.midY - moving.y)
            let delta = CGSize(width: 2 * (fixed.x - moving.x) + 3, height: 2 * (fixed.y - moving.y) + 3)
            let result = handle.resized(rect, delta: delta, constrained: false)
            if moving.x == rect.midX { #expect(result.width == rect.width && result.minX == rect.minX) }
            else { #expect(handle.point(in: result).x == fixed.x) }
            if moving.y == rect.midY { #expect(result.height == rect.height && result.minY == rect.minY) }
            else { #expect(handle.point(in: result).y == fixed.y) }
        }
        let constrained = RectangleHandle.bottomRight.resized(rect, delta: CGSize(width: 100, height: 1), constrained: true)
        #expect(constrained == CGRect(x: 20, y: 40, width: 200, height: 120))
        let collapsed = RectangleHandle.left.resized(rect, delta: CGSize(width: 100, height: 5), constrained: true)
        #expect(collapsed.width == 1 && collapsed.height == 60)
    }

    @Test func closestVisibleHandleWinsOnThinAndSmallRectangles() throws {
        for scale: CGFloat in [0.5, 1, 2] {
            for size in [CGSize(width: 100, height: 12), CGSize(width: 8, height: 8)] {
                let box = CGRect(x: 20, y: 20, width: size.width / scale, height: size.height / scale)
                var model = RectangleMarkup()
                model.commit(RectangleMark(rect: box, style: model.style), replacing: nil)
                for handle in RectangleHandle.allCases {
                    let point = handle.point(in: box)
                    let hit = model.hit(at: point, scale: scale)
                    #expect(hit == .resize(0, handle))
                    var gesture = try #require(RectangleGesture(at: point, scale: scale, markup: &model, canCreate: true))
                    gesture.update(to: CGPoint(x: point.x + 3 / scale, y: point.y + 3 / scale),
                                   shift: true, markup: model)
                    let resized = try #require(gesture.preview?.rect)
                    switch handle {
                    case .left, .right:
                        #expect(resized.minY == box.minY && resized.height == box.height)
                        #expect(resized.width != box.width)
                    case .top, .bottom:
                        #expect(resized.minX == box.minX && resized.width == box.width)
                        #expect(resized.height != box.height)
                    default: break
                    }
                }
            }
        }
    }

    @Test func hiddenHandlesAreSkippedAndEqualDistancesResolveConsistently() {
        var model = RectangleMarkup()
        let box = CGRect(x: -5, y: 10, width: 18, height: 20)
        model.commit(RectangleMark(rect: box, style: model.style), replacing: nil)
        let hit = model.hit(at: CGPoint(x: 0, y: 10), scale: 1, imageSize: CGSize(width: 60, height: 80))
        #expect(hit == .resize(0, .top))
        let tie = model.hit(at: CGPoint(x: 8.5, y: 10), scale: 1)
        #expect(tie == .resize(0, .top))
    }

    @Test func shiftUsesLongerAxisAndSwitchesWithoutPointerMotion() throws {
        var model = RectangleMarkup()
        var gesture = try #require(RectangleGesture(at: CGPoint(x: 8, y: 9), scale: 1, markup: &model, canCreate: true))
        gesture.update(to: CGPoint(x: 8, y: 49), shift: true, markup: model)
        #expect(gesture.preview?.rect == CGRect(x: 8, y: 9, width: 40, height: 40))
        gesture.update(to: CGPoint(x: 58, y: 20), shift: true, markup: model)
        #expect(gesture.preview?.rect == CGRect(x: 8, y: 9, width: 50, height: 50))
        gesture.update(to: gesture.last, shift: false, markup: model)
        gesture.commit(to: &model)
        #expect(model.marks.first?.rect == CGRect(x: 8, y: 9, width: 50, height: 11))
        model.undo()
        #expect(model.marks.isEmpty)
    }

    @Test func stylesAndStrokeWidthsStayWithCreatedMarks() throws {
        var model = marked()
        model.style = RectangleStyle(rgb: 0x007AFF, width: 12)
        model.commit(RectangleMark(rect: rect, style: model.style), replacing: nil)
        model.selected = nil
        #expect(model.hit(at: CGPoint(x: 70, y: 34), scale: 1) == .move(1))
        #expect(model.hit(at: CGPoint(x: 70, y: 33), scale: 1) == nil)
        #expect(model.marks[0].style == RectangleStyle())
        #expect(model.marks[1].style == model.style)
        #expect(RectangleStyle.draggedWidth(from: 4, dx: 8, dy: 0) == 6)
        #expect(RectangleStyle.draggedWidth(from: 4, dx: 8, dy: -8) == 4)
        #expect(RectangleStyle.draggedWidth(from: 4, dx: -32, dy: 0) == 1)
        #expect(RectangleStyle.draggedWidth(from: 9998, dx: 0, dy: 20) == 9999)
    }

    @Test func moveResizeUndoHandoffRedoDeleteAndBranch() throws {
        var model = marked()
        var move = try #require(RectangleGesture(at: CGPoint(x: 45, y: 40), scale: 1, markup: &model, canCreate: true))
        move.update(to: CGPoint(x: 55, y: 45), shift: false, markup: model)
        move.commit(to: &model)
        let moved = rect.offsetBy(dx: 10, dy: 5)
        #expect(model.marks[0].rect == moved)
        var resize = try #require(RectangleGesture(at: moved.origin, scale: 1, markup: &model, canCreate: true))
        resize.update(to: CGPoint(x: 0, y: 5), shift: false, markup: model)
        resize.commit(to: &model)
        model.undo()
        #expect(model.marks[0].rect == moved)
        var noop = try #require(RectangleGesture(at: moved.origin, scale: 1, markup: &model, canCreate: true))
        noop.update(to: CGPoint(x: 54, y: 6), shift: false, markup: model)
        noop.update(to: moved.origin, shift: false, markup: model)
        noop.commit(to: &model)
        #expect(model.canRedo)
        var imported = try RectangleMarkup(history: model.history(), tint: model.style.hex)
        #expect(imported.canRedo && imported.selected == 0)
        imported.redo()
        #expect(imported.marks.first?.rect == CGRect(x: 0, y: 5, width: 130, height: 100))
        imported.deleteSelection()
        #expect(imported.marks.isEmpty)
        imported.undo()
        #expect(imported.marks.count == 1)
        imported.undo()
        #expect(imported.marks[0].rect == moved)
        imported.deleteSelection()
        #expect(!imported.canRedo)
    }
}
