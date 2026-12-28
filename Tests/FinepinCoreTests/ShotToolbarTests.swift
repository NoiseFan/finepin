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
}
