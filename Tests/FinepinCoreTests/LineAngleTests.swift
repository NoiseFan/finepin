import Foundation
import Testing
@testable import FinepinCore

struct LineAngleTests {
    private let origin = CGPoint(x: 410, y: 275)
    private let size = CGSize(width: 840, height: 550)

    private func point(_ degrees: CGFloat, length: CGFloat = 228) -> CGPoint {
        let radians = degrees * .pi / 180
        return CGPoint(x: origin.x + length * cos(radians), y: origin.y + length * sin(radians))
    }

    @Test func everyHalfStepRoundsAwayFromZeroAndPreservesDistance() throws {
        var markup = ShapeMarkup()
        markup.tool = .line
        var drag = try #require(ShapeGesture(at: origin, scale: 0.5, markup: &markup, canCreate: true, imageSize: size))
        for sign: CGFloat in [-1, 1] {
            for index in 0..<12 {
                let lower = CGFloat(index * 15)
                for offset: CGFloat in [-0.000001, 0, 0.000001] {
                    let pointer = point(sign * (lower + 7.5 + offset))
                    drag.update(to: pointer, shift: true, markup: markup)
                    let expected = point(sign * (offset < 0 ? lower : lower + 15))
                    let line = try #require(drag.preview?.shaft)
                    #expect(line.start == origin && drag.last == pointer)
                    #expect(hypot(line.end.x - expected.x, line.end.y - expected.y) < 0.000001)
                    #expect(abs(hypot(line.end.x - origin.x, line.end.y - origin.y) - 228) < 0.000001)
                }
            }
        }
    }

    @Test func snappingUsesRawPointerBeforeClippingAndCanBeReleasedAtRest() throws {
        var markup = ShapeMarkup()
        markup.tool = .line
        let start = CGPoint(x: 770, y: 120)
        let outside = CGPoint(x: 1000, y: 218)
        var drag = try #require(ShapeGesture(at: start, scale: 1, markup: &markup, canCreate: true, imageSize: size))
        drag.update(to: outside, shift: false, markup: markup)
        let free = try #require(drag.preview?.shaft)
        #expect(free.end.x == size.width && abs(free.end.y - (120 + 70 * 98.0 / 230)) < 0.000001)
        drag.update(to: drag.last, shift: true, markup: markup)
        let snapped = try #require(drag.preview?.shaft)
        #expect(snapped.end.x == size.width && abs(snapped.end.y - (120 + 70 / sqrt(3.0))) < 0.000001)
        drag.update(to: drag.last, shift: false, markup: markup)
        #expect(drag.preview?.shaft == free && drag.last == outside)
        let inside = CGPoint(x: 812, y: 144)
        drag.update(to: inside, shift: false, markup: markup)
        #expect(drag.preview?.shaft?.end == inside)
        // This pointer is inside but its horizontal projection leaves the crop.
        drag.update(to: CGPoint(x: 839.9, y: 127), shift: true, markup: markup)
        #expect(drag.preview?.shaft?.end == CGPoint(x: 840, y: 120))
        drag.update(to: start, shift: true, markup: markup)
        #expect(drag.preview == nil)
        drag.update(to: CGPoint(x: 770.5, y: 120.01), shift: true, markup: markup)
        drag.commit(to: &markup)
        #expect(markup.marks.first?.shaft?.end.y == 120 && markup.canUndo)
    }

    @Test func snappedCardinalDirectionsStayOnTheirEdges() {
        let bounds = CGRect(origin: .zero, size: size)
        let top = LineGeometry(start: CGPoint(x: 200, y: 0), end: CGPoint(x: 80, y: -1))
        let right = LineGeometry(start: CGPoint(x: 840, y: 65), end: CGPoint(x: 841, y: 300))
        let horizontal = top.snappedTo15Degrees().clipped(to: bounds)
        let vertical = right.snappedTo15Degrees().clipped(to: bounds)
        #expect(horizontal.end.y == 0 && horizontal.end.x < 81)
        #expect(vertical.end.x == 840 && vertical.end.y > 299)
    }

    @Test func onlyLineCreationSnaps() throws {
        let end = point(23)
        for tool in [AnnotationHandoff.Tool.line, .arrow] {
            var markup = ShapeMarkup()
            markup.tool = tool
            var draw = try #require(ShapeGesture(at: origin, scale: 1, markup: &markup, canCreate: true, imageSize: size))
            draw.update(to: end, shift: tool == .arrow, markup: markup)
            draw.commit(to: &markup)
            #expect(markup.marks.first?.shaft?.end == end)
            var edit = try #require(ShapeGesture(at: end, scale: 1, markup: &markup, canCreate: true, imageSize: size))
            edit.update(to: point(39), shift: true, markup: markup)
            #expect(edit.preview?.shaft?.end == point(39))
        }
    }
}
