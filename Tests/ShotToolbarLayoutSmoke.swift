import AppKit

@main
struct ShotToolbarLayoutSmoke {
    static func main() {
        let size = ShotToolbarLayout.size(buttonCount: 20, dividerCount: 2)
        precondition(size.height == ShotToolbar.toolbarHeight)
        precondition(size.width > 20 * ShotToolbar.buttonSide)
        precondition(size.width < 1_000)
        print("SHOT_TOOLBAR_LAYOUT_PASS width=\(Int(size.width)) height=\(Int(size.height))")
    }
}
