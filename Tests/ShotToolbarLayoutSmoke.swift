import AppKit

@main
@MainActor
struct ShotToolbarLayoutSmoke {
    static func main() {
        let toolbar = ShotToolbar(contents: .all(allowsScrolling: true)) { _ in }
        let size = toolbar.preferredSize
        let expectedButtonCount = ShotToolbarTool.allCases.count + 2 + 1 + 1 + ShotToolbarOutput.allCases.count
        let expected = ShotToolbarLayout.size(buttonCount: expectedButtonCount, dividerCount: 2)
        precondition(size.width == expected.width && size.height == expected.height)
        precondition(size.width > 20 * ShotToolbarLayout.buttonSide)
        precondition(size.width < 1_000)
        print("SHOT_TOOLBAR_LAYOUT_PASS width=\(Int(size.width)) height=\(Int(size.height))")

        var actions: [ShotToolbarAction] = []
        let region = ShotToolbar(contents: .regionActions) { actions.append($0) }
        let buttons = region.subviews.compactMap { $0 as? NSButton }
        precondition(buttons.map { $0.accessibilityIdentifier() } == ["tool.rectangle", "tool.arrow", "tool.text", "tool.mosaic", "undo", "redo", "cancel", "output.editor", "output.save", "output.saveAs", "output.copy"])
        precondition(buttons.suffix(4).allSatisfy { !$0.isEnabled })
        region.update(state: ShotToolbarState(selectedTool: .rectangle, canUndo: true, canRedo: true, canOutput: true))
        region.frame.size = region.preferredSize
        region.layoutSubtreeIfNeeded()
        for button in buttons {
            precondition(!button.frame.isEmpty && region.bounds.contains(button.frame))
            precondition(button.isEnabled && button.image != nil)
            precondition(button.accessibilityLabel()?.isEmpty == false)
            button.performClick(nil)
        }
        precondition(actions == [.tool(.rectangle), .tool(.arrow), .tool(.text), .tool(.mosaic), .undo, .redo, .cancel, .output(.editor), .output(.save), .output(.saveAs), .output(.copy)])
        print("SHOT_TOOLBAR_REGION_ACTIONS_PASS")
    }
}
