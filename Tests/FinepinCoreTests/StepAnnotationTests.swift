import Foundation
import Testing
@testable import FinepinCore

struct StepAnnotationTests {
    private let bounds = CGRect(x: 0, y: 0, width: 180, height: 90)

    private func step(_ number: Int) -> StepAnnotation {
        StepAnnotation(number: number, center: CGPoint(x: 25, y: 30), scale: 2)
    }

    @Test func nextNumberFollowsSurvivingMaximumAndReusesOnlyTheNumber() throws {
        var steps = [step(1), step(2), step(3)]
        steps.remove(at: 1)
        #expect(StepAnnotation.nextNumber(in: steps) == 4)
        let removed = steps.removeLast()
        let next = try #require(StepAnnotation.nextNumber(in: steps))
        #expect(next == 2)
        steps.append(step(next))
        let replacement = step(try #require(StepAnnotation.nextNumber(in: steps)))
        #expect(replacement.number == removed.number)
        #expect(replacement.id != removed.id)
        steps.removeAll()
        #expect(StepAnnotation.nextNumber(in: steps) == 1)
        #expect(StepAnnotation.nextNumber(in: [step(99)]) == 100)
        #expect(StepAnnotation.nextNumber(in: [step(Int.max)]) == nil)
    }

    @Test func hiddenStepSurvivesCropAndCodingWithoutRenumbering() throws {
        let original = step(3).withComment("Last")
        let hidden = original.offset(by: CGSize(width: -90, height: -60))
        #expect(hidden.valid && hidden.center == CGPoint(x: -65, y: -30))
        let data = try JSONEncoder().encode(hidden)
        let restored = try JSONDecoder().decode(StepAnnotation.self, from: data)
        #expect(StepAnnotation.nextNumber(in: [restored, step(1)]) == 4)
        #expect(restored.offset(by: CGSize(width: 90, height: 60)) == original)
    }

    @Test func whitespaceClearsOnlyTheComment() {
        let original = step(1)
        let input = "  8 🙂\r\nsecond line  \n"
        let edited = original.withComment(input)
        #expect(edited.comment == input && edited.valid)
        #expect(edited.withComment(input) == edited)
        #expect(edited.withComment("\t \r\n\u{3000}") == original)
        #expect(edited.withComment("") == original)
    }

    @Test func movementUsesPointerDeltaAndClampsOnlyTheCenter() {
        let original = step(4).withComment("Keep")
        let moved = original.moved(by: CGSize(width: 30, height: -14), in: bounds)
        #expect(moved.center == CGPoint(x: 55, y: 16))
        #expect(moved.moved(by: CGSize(width: -30, height: 14), in: bounds) == original)
        let edge = original.moved(by: CGSize(width: -200, height: 200), in: bounds)
        #expect(edge.center == CGPoint(x: 0, y: 90))
        let clipped = original.offset(by: CGSize(width: -28, height: 0))
        #expect(clipped.moved(by: .zero, in: bounds) == clipped)
    }

    @Test func rejectsInvalidGeometryAndNumber() {
        #expect(!step(0).valid)
        #expect(!StepAnnotation(number: 1, center: .zero, scale: 0).valid)
        #expect(!StepAnnotation(number: 1, center: CGPoint(x: CGFloat.infinity, y: 0), scale: 1).valid)
    }
}
