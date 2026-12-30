import CoreGraphics
import Testing
@testable import FinepinCore

struct ShotToolbarTests {
    @Test func toolbarLayoutFitsItsControls() {
        let size = ShotToolbarLayout.size(buttonCount: 20, dividerCount: 2)
        #expect(size.height == ShotToolbarLayout.toolbarHeight)
        #expect(size.width > 20 * ShotToolbarLayout.buttonSide)
        #expect(size.width < 1_000)
    }

    @Test func stateIsEquatableAndDefaultsToDisabledOutputs() {
        let state = ShotToolbarState()
        #expect(state.selectedTool == nil)
        #expect(!state.canUndo)
        #expect(!state.canOutput)
        #expect(state == ShotToolbarState())
    }

    @Test func copyToolbarSitsBelowTheSelectionAndAlignsWithItsRightEdge() {
        let frame = ShotToolbarLayout.frame(size: CGSize(width: 56, height: 44),
                                            beside: CGRect(x: 110, y: 180, width: 200, height: 90),
                                            in: CGRect(x: 12, y: 30, width: 500, height: 400))
        #expect(frame == CGRect(x: 254, y: 128, width: 56, height: 44))
    }

    @Test func copyToolbarMovesAboveANearBottomSelectionAndClearsTheSideInset() {
        let frame = ShotToolbarLayout.frame(size: CGSize(width: 56, height: 44),
                                            beside: CGRect(x: 0, y: 26, width: 31, height: 74),
                                            in: CGRect(x: 12, y: 30, width: 500, height: 400))
        #expect(frame == CGRect(x: 12, y: 108, width: 56, height: 44))
    }

    @Test func copyToolbarStaysOnScreenForFullHeightSelection() {
        let visibleBounds = CGRect(x: 12, y: 30, width: 500, height: 400)
        let frame = ShotToolbarLayout.frame(size: CGSize(width: 56, height: 44),
                                            beside: CGRect(x: 0, y: 0, width: 524, height: 454),
                                            in: visibleBounds)
        #expect(frame == CGRect(x: 456, y: 386, width: 56, height: 44))
    }
}
