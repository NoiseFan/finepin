import Foundation
import Testing
@testable import FinepinCore

struct TextAnnotationTests {
    let start = CGPoint(x: 12, y: 8)
    let red = ShapeStyle(width: 24)

    private func draft(_ string: String, id: UUID? = nil, range: NSRange = NSRange(location: 0, length: 0)) -> PendingText {
        PendingText(originalID: id, origin: start, content: string, selection: range, style: red)
    }

    @Test func preservedWhitespaceAndClearingAnExistingMark() throws {
        var model = ShapeMarkup()
        model.tool = .text
        model.commitText(draft("   \n\t"), scale: 1)
        #expect(!model.canUndo)
        let content = "  Hello\n中🙂  "
        model.commitText(draft(content), scale: 2)
        let mark = try #require(model.marks.first?.text)
        #expect(mark.content == content && mark.scale == 2)
        let original = draft(content, id: mark.id)
        #expect(!model.hasChanges(original, scale: 2))
        model.commitText(original, scale: 2)
        #expect(try model.history().undoCount == 1)
        model.commitText(draft(" \n", id: mark.id), scale: 2)
        #expect(model.marks.isEmpty)
        model.undo()
        #expect(model.marks.first?.text == mark)
        model.redo()
        #expect(model.marks.isEmpty)
    }

    @Test func keepsUTF16SelectionAndRejectsAnOffsetInsideAnEmoji() throws {
        let chosen = try draft("A🙂B", range: NSRange(location: 1, length: 2)).payload()
        #expect(chosen.selectionStart == 1 && chosen.selectionLength == 2)
        #expect(throws: AnnotationHandoff.ValidationError.invalidDraftSelection) {
            try draft("A🙂B", range: NSRange(location: 2, length: 1)).payload()
        }
    }

    @Test func emptyTrailingLineAndCaptureScale() {
        let one = TextLayout(content: "Hello", style: red, captureScale: 1)
        let two = TextLayout(content: "Hello\n", style: red, captureScale: 1)
        let retina = TextLayout(content: "Hello", style: red, captureScale: 2)
        #expect(one.size.width == two.size.width)
        #expect(two.size.height == one.size.height * 2)
        #expect(retina.size.width > one.size.width * 1.8)
        #expect(TextLayout(content: "Hello\r\nWorld", style: red, captureScale: 1).lines.count == 2)
    }

    @Test func mixedHistoryAndIndependentTextStyleRoundTrip() throws {
        var model = ShapeMarkup()
        model.commit(ShapeMark(rect: CGRect(x: 3, y: 2, width: 100, height: 50), style: model.style), replacing: nil)
        model.tool = .text
        model.commitText(draft("Example"), scale: 1)
        let old = try #require(model.marks[1].text)
        model.style = ShapeStyle(rgb: 0x007AFF, width: 44)
        model.commit(ShapeMark(text: old, style: model.style), replacing: 1)
        model.undo()
        var restored = try ShapeMarkup(history: model.history(), tint: model.style.hex)
        #expect(restored.marks[1].style == red && restored.style.width == 44)
        #expect(restored.marks.first?.rect?.width == 100 && restored.canRedo)
        restored.redo()
        #expect(restored.marks[1].style == model.style && restored.marks[1].text == old)
        restored.tool = .arrow
        #expect(restored.style == ShapeStyle())
        restored.undo()
        restored.deleteSelection()
        #expect(!restored.canRedo && restored.marks.count == 1)
    }
}
