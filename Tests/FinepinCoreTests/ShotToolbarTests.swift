import CoreGraphics
import Testing
@testable import FinepinCore

struct ShotToolbarTests {
    @Test func regionWidthFollowsVisibleIconsAndSeparators() {
        let metrics = ShotToolbarLayout.region
        #expect(metrics.size(buttonCount: 18, dividerCount: 2) == CGSize(width: 690, height: 44))
        #expect(metrics.size(buttonCount: 16, dividerCount: 2) == CGSize(width: 618, height: 44))
        #expect(metrics.size(buttonCount: 15, dividerCount: 2) == CGSize(width: 582, height: 44))
        #expect(metrics.size(buttonCount: 14, dividerCount: 2) == CGSize(width: 546, height: 44))
        #expect(metrics.size(buttonCount: 13, dividerCount: 2) == CGSize(width: 510, height: 44))
        #expect(metrics.size(buttonCount: 12, dividerCount: 2) == CGSize(width: 474, height: 44))
        #expect(metrics.size(buttonCount: 11, dividerCount: 2) == CGSize(width: 438, height: 44))
        #expect(metrics.size(buttonCount: 17, dividerCount: 2) == CGSize(width: 654, height: 44))
        #expect(ShotToolbarLayout.standard.size(buttonCount: 5, dividerCount: 0) == CGSize(width: 216, height: 44))
    }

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

    @Test func regionToolbarSitsBelowTheSelectionAndAlignsWithItsRightEdge() {
        let frame = ShotToolbarLayout.frame(size: CGSize(width: 426, height: 44),
                                            beside: CGRect(x: 260, y: 180, width: 200, height: 90),
                                            in: CGRect(x: 12, y: 30, width: 500, height: 400))
        #expect(frame == CGRect(x: 34, y: 128, width: 426, height: 44))
    }

    @Test func regionToolbarMovesAboveANearBottomSelectionAndClearsTheSideInset() {
        let frame = ShotToolbarLayout.frame(size: CGSize(width: 426, height: 44),
                                            beside: CGRect(x: 0, y: 26, width: 31, height: 74),
                                            in: CGRect(x: 12, y: 30, width: 500, height: 400))
        #expect(frame == CGRect(x: 12, y: 108, width: 426, height: 44))
    }

    @Test func regionToolbarStaysOnScreenForFullHeightSelection() {
        let visibleBounds = CGRect(x: 12, y: 30, width: 500, height: 400)
        let frame = ShotToolbarLayout.frame(size: CGSize(width: 426, height: 44),
                                            beside: CGRect(x: 0, y: 0, width: 524, height: 454),
                                            in: visibleBounds)
        #expect(frame == CGRect(x: 86, y: 386, width: 426, height: 44))
    }
}
