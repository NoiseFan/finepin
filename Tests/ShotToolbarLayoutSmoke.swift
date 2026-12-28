import AppKit

@main
@MainActor
struct ShotToolbarLayoutSmoke {
    static func main() {
        let toolbar = ShotToolbar(allowsScrolling: true) { _ in }
        let size = toolbar.preferredSize
        let expectedButtonCount = ShotToolbarTool.allCases.count + 2 + 1 + 1 + ShotToolbarOutput.allCases.count
        let expected = ShotToolbarLayout.size(buttonCount: expectedButtonCount, dividerCount: 2)
        precondition(size.width == expected.width && size.height == expected.height)
        precondition(size.width > 20 * ShotToolbarLayout.buttonSide)
        precondition(size.width < 1_000)
        print("SHOT_TOOLBAR_LAYOUT_PASS width=\(Int(size.width)) height=\(Int(size.height))")
    }
}
