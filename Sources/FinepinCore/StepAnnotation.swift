import Foundation

/// Step geometry uses the same top-left crop pixels as the other marks.
/// The owning ShapeMark carries the color and the history tracks its stack position.
struct StepAnnotation: Codable, Equatable {
    let id: UUID
    let number: Int
    let scale: CGFloat
    private(set) var center: CGPoint
    private(set) var comment: String

    init(number: Int, center: CGPoint, scale: CGFloat) {
        id = UUID()
        self.number = number
        self.center = center
        self.scale = scale
        comment = ""
    }

    var valid: Bool {
        number > 0 && center.x.isFinite && center.y.isFinite && scale.isFinite && scale > 0
            && comment == Self.normalized(comment)
    }

    /// Use all live steps, including those outside the current crop.
    static func nextNumber(in steps: some Sequence<StepAnnotation>) -> Int? {
        let maximum = steps.lazy.map(\.number).max() ?? 0
        return maximum == Int.max ? nil : maximum + 1
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : text
    }

    func withComment(_ text: String) -> Self {
        var result = self
        result.comment = Self.normalized(text)
        return result
    }

    /// Translating a crop origin can put the center outside the new image.
    func offset(by delta: CGSize) -> Self {
        var result = self
        result.center.x += delta.width
        result.center.y += delta.height
        return result
    }

    /// Apply pointer travel to the original center, preserving the grab offset.
    func moved(by delta: CGSize, in bounds: CGRect) -> Self {
        guard delta != .zero else { return self }
        var result = offset(by: delta)
        result.center.x = min(bounds.maxX, max(bounds.minX, result.center.x))
        result.center.y = min(bounds.maxY, max(bounds.minY, result.center.y))
        return result
    }
}

extension ShapeMarkup {
    var nextStepNumber: Int? {
        StepAnnotation.nextNumber(in: marks.lazy.compactMap(\.step))
    }

    var selectedStep: ShapeMark? {
        guard let selected, marks[selected].step != nil else { return nil }
        return marks[selected]
    }

    mutating func setStepColor(_ rgb: Int) {
        guard tool == .stepNumber, ShapeStyle.palette.contains(rgb) else { return }
        style.rgb = rgb
        if let step = selectedStep?.step {
            commit(ShapeMark(step: step, style: style), replacing: selected)
        }
    }

    // Validate redo entries as well as visible marks. Reusing a deleted
    // number must never revive its draft or silently replace another step.
    func validStepChange(from before: ShapeMark?, to after: ShapeMark?) -> Bool {
        guard let after else { return true }
        guard let step = after.step else { return before?.step == nil }
        if let before {
            return step.id == before.step?.id && step.number == before.step?.number && step.scale == before.step?.scale
        }
        return step.number == nextStepNumber && !marks.contains { $0.step?.id == step.id }
    }
}
