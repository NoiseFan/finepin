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

        var action: ShotToolbarAction?
        let copyToolbar = ShotToolbar(contents: .regionCopy) { action = $0 }
        precondition(copyToolbar.subviews.count == 1)
        guard let button = copyToolbar.subviews.first as? NSButton else {
            preconditionFailure("Copy toolbar should contain a native button")
        }
        precondition(button.accessibilityIdentifier() == "output.copy")
        precondition(!button.isEnabled)
        copyToolbar.update(state: ShotToolbarState(canOutput: true))
        precondition(button.isEnabled)
        button.performClick(nil)
        precondition(action == .output(.copy))
        print("SHOT_TOOLBAR_REGION_COPY_PASS")
    }
}
