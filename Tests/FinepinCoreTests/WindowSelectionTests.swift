import CoreGraphics
import Testing
@testable import FinepinCore

struct WindowSelectionTests {
    private let display = CGRect(x: 0, y: 0, width: 240, height: 180)
    private let front = CGRect(x: 30, y: 30, width: 90, height: 70)
    private let back = CGRect(x: 70, y: 40, width: 100, height: 90)

    @Test func firstVisibleWindowWinsAndExposedBackWindowCanBePreselected() {
        let targets = stackedTargets()
        #expect(targets.target(at: CGPoint(x: 80, y: 50), from: display) == .window(1))
        #expect(targets.highlight(at: CGPoint(x: 80, y: 50), on: display) == front)
        #expect(targets.target(at: CGPoint(x: 150, y: 70), from: display) == .window(2))
        #expect(targets.highlight(at: CGPoint(x: 150, y: 70), on: display) == back)
    }

    @Test func blockingSurfaceClearsPreselectionInsteadOfFallingThrough() {
        let targets = FinepinWindowTargets(frontToBack: [
            .init(id: 1, bounds: front, blockingSurface: true),
            .init(id: 2, bounds: back)
        ])
        #expect(targets.target(at: CGPoint(x: 80, y: 50), from: display) == .blocked)
        #expect(targets.highlight(at: CGPoint(x: 80, y: 50), on: display) == nil)
    }

    @Test func candidateThresholdUsesBothWindowSides() {
        let narrow = FinepinWindowTargets.Entry(id: 1, bounds: CGRect(x: 0, y: 0, width: 39, height: 60))
        let wide = FinepinWindowTargets.Entry(id: 2, bounds: CGRect(x: 50, y: 0, width: 40, height: 60))
        #expect(!narrow.isSelectable)
        #expect(wide.isSelectable)
    }

    @Test func shiftClicksToggleWindowsAndReleaseConfirmsTheRemainingSet() {
        var controller = FinepinWindowSelectionController(targets: stackedTargets())
        _ = controller.setShiftHeld(true)

        controller.beginPointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1, shiftHeld: true)
        #expect(controller.endPointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1,
                                      shiftHeld: true) == .toggled([1]))
        controller.beginPointer(at: CGPoint(x: 150, y: 70), display: display, displayID: 1, shiftHeld: true)
        #expect(controller.endPointer(at: CGPoint(x: 150, y: 70), display: display, displayID: 1,
                                      shiftHeld: true) == .toggled([1, 2]))
        controller.beginPointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1, shiftHeld: true)
        #expect(controller.endPointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1,
                                      shiftHeld: true) == .toggled([2]))
        #expect(controller.releaseShift() == .confirmed([2]))
        #expect(controller.selectedWindowIDs.isEmpty)
    }

    @Test func firstSelectionLocksTheDisplayUntilTheLastWindowIsRemoved() {
        let secondary = CGRect(x: 300, y: 0, width: 240, height: 180)
        var controller = FinepinWindowSelectionController(targets: FinepinWindowTargets(frontToBack: [
            .init(id: 1, bounds: front),
            .init(id: 2, bounds: CGRect(x: 350, y: 40, width: 100, height: 90))
        ]))
        _ = controller.setShiftHeld(true)
        controller.beginPointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1, shiftHeld: true)
        _ = controller.endPointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1, shiftHeld: true)
        controller.updatePointer(at: CGPoint(x: 80, y: 50), display: secondary, displayID: 2)
        #expect(controller.hoveredWindowID == nil)
        controller.beginPointer(at: CGPoint(x: 80, y: 50), display: secondary, displayID: 2, shiftHeld: true)
        #expect(controller.endPointer(at: CGPoint(x: 80, y: 50), display: secondary, displayID: 2,
                                      shiftHeld: true) == .ignored)
        controller.beginPointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1, shiftHeld: true)
        #expect(controller.endPointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1,
                                      shiftHeld: true) == .toggled([]))
        #expect(controller.selectedWindowIDs.isEmpty)
    }

    @Test func dragPastThresholdDoesNotToggleOrConfirmAWindow() {
        var controller = FinepinWindowSelectionController(targets: stackedTargets())
        _ = controller.setShiftHeld(true)
        controller.beginPointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1, shiftHeld: true)
        controller.movePointer(to: CGPoint(x: 84, y: 50))
        #expect(controller.endPointer(at: CGPoint(x: 84, y: 50), display: display, displayID: 1,
                                      shiftHeld: true) == .ignored)
        #expect(controller.selectedWindowIDs.isEmpty)
    }

    @Test func releasingShiftWhilePointerIsDownDefersConfirmationUntilMouseUp() {
        var controller = FinepinWindowSelectionController(targets: stackedTargets())
        _ = controller.setShiftHeld(true)
        controller.beginPointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1, shiftHeld: true)
        #expect(controller.releaseShift() == .ignored)
        #expect(controller.endPointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1,
                                      shiftHeld: false) == .confirmed([1]))
    }

    @Test func shiftPressedDuringAnOrdinaryGestureDoesNotAffectTheNextGesture() {
        var controller = FinepinWindowSelectionController(targets: stackedTargets())
        controller.beginPointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1, shiftHeld: false)
        _ = controller.setShiftHeld(true, pointerIsDown: true)
        _ = controller.setShiftHeld(false, pointerIsDown: true)
        #expect(controller.endPointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1,
                                      shiftHeld: false) == .confirmed([1]))

        _ = controller.setShiftHeld(true)
        controller.beginPointer(at: CGPoint(x: 150, y: 70), display: display, displayID: 1, shiftHeld: true)
        #expect(controller.endPointer(at: CGPoint(x: 150, y: 70), display: display, displayID: 1,
                                      shiftHeld: true) == .toggled([2]))
    }

    private func stackedTargets() -> FinepinWindowTargets {
        FinepinWindowTargets(frontToBack: [
            .init(id: 1, bounds: front),
            .init(id: 2, bounds: back)
        ])
    }
}
