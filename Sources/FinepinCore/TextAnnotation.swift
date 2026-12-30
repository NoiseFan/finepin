import CoreGraphics
import CoreText
import Foundation

struct TextAnnotation: Codable, Equatable {
    let id: UUID
    let origin: CGPoint
    let content: String
    let scale: CGFloat

    var hasContent: Bool { !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var valid: Bool { origin.x.isFinite && origin.y.isFinite && scale.isFinite && scale > 0 && hasContent }

    /// Layout is independent of the visible crop. A long line is clipped,
    /// never rewrapped, when zooming or transferring to the editor.
    func layout(style: ShapeStyle) -> TextLayout {
        TextLayout(content: content, style: style, captureScale: scale)
    }

    func bounds(style: ShapeStyle) -> CGRect {
        CGRect(origin: origin, size: layout(style: style).size)
    }
}

struct TextLayout {
    let lines: [CTLine]
    let size: CGSize
    let lineHeight: CGFloat
    let baseline: CGFloat

    init(content: String, style: ShapeStyle, captureScale: CGFloat) {
        let font = CTFontCreateUIFontForLanguage(.system, CGFloat(style.width) * captureScale, nil)!
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): style.color
        ]
        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        lines = normalized.components(separatedBy: "\n").map { line in
            CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes))
        }
        // Match AppKit's per-metric rounding so committing a draft does
        // not move its baseline or add vertical drift on subsequent lines.
        baseline = CTFontGetAscent(font).rounded()
        lineHeight = baseline + CTFontGetDescent(font).rounded() + CTFontGetLeading(font).rounded()
        let width = lines.map { CTLineGetTypographicBounds($0, nil, nil, nil) }.max() ?? 0
        size = CGSize(width: max(12 * captureScale, ceil(width) + 3 * captureScale),
                      height: CGFloat(lines.count) * lineHeight)
    }

    func draw(at origin: CGPoint, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        for (i, line) in lines.enumerated() {
            context.textPosition = CGPoint(x: 0, y: -baseline - CGFloat(i) * lineHeight)
            CTLineDraw(line, context)
        }
    }
}

struct PendingText: Equatable {
    let originalID: UUID?
    let origin: CGPoint
    let content: String
    let selection: NSRange
    let style: ShapeStyle
    var isStep = false

    func payload() throws -> AnnotationHandoff.Draft {
        try .init(annotationID: originalID, text: content, cursorOffset: selection.location,
                  selectionStart: selection.length == 0 ? nil : selection.location,
                  selectionLength: selection.length,
                  style: .init(tool: isStep ? .stepNumber : .text, colorHex: style.hex, fontSize: isStep ? 12 : Double(style.width)))
    }

    func proposedMark(scale: CGFloat) -> ShapeMark? {
        let text = TextAnnotation(id: originalID ?? UUID(), origin: origin, content: content, scale: scale)
        return text.hasContent ? ShapeMark(text: text, style: style) : nil
    }
}

extension ShapeMarkup {
    var selectedText: ShapeMark? {
        guard let selected, marks[selected].text != nil else { return nil }
        return marks[selected]
    }

    func hasChanges(_ draft: PendingText, scale: CGFloat) -> Bool {
        if draft.isStep {
            guard let step = selectedStep?.step, draft.originalID == step.id else { return false }
            return step != step.withComment(draft.content)
        }
        let original = draft.originalID.flatMap { id in marks.first { $0.text?.id == id } }
        return original != draft.proposedMark(scale: scale)
    }

    mutating func commitText(_ draft: PendingText, scale: CGFloat) {
        if draft.isStep {
            guard let mark = selectedStep, let step = mark.step, draft.originalID == step.id else { return }
            commit(ShapeMark(step: step.withComment(draft.content), style: mark.style), replacing: selected)
            return
        }
        let index = draft.originalID.flatMap { id in marks.firstIndex { $0.text?.id == id } }
        guard draft.originalID == nil || index != nil else { return }
        commit(draft.proposedMark(scale: scale), replacing: index)
    }
}
