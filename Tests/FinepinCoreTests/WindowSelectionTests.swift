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

    @Test func mouseUpChecksDistanceEvenWithoutMoveEvents() {
        var controller = FinepinWindowSelectionController(targets: stackedTargets())
        let start = CGPoint(x: 80, y: 50)
        for end in [CGPoint(x: 84, y: 50), CGPoint(x: 83, y: 53)] {
            controller.beginPointer(at: start, display: display, displayID: 1, shiftHeld: false)
            #expect(controller.endPointer(at: end, display: display, displayID: 1, shiftHeld: false) == .ignored)
        }
        controller.beginPointer(at: start, display: display, displayID: 1, shiftHeld: false)
        #expect(controller.endPointer(at: CGPoint(x: 83.9, y: 50), display: display, displayID: 1,
                                      shiftHeld: false) == .confirmed([1]))
    }

    @Test func shiftDragNeverTogglesAndReleaseConfirmsOnlyThePriorSelection() {
        var controller = selectingFrontWindow()
        let start = CGPoint(x: 150, y: 70)
        let end = CGPoint(x: 150, y: 74)
        controller.beginPointer(at: start, display: display, displayID: 1, shiftHeld: true)
        #expect(controller.endPointer(at: end, display: display, displayID: 1, shiftHeld: true) == .ignored)
        #expect(controller.selectedWindowIDs == [1])

        controller.beginPointer(at: start, display: display, displayID: 1, shiftHeld: true)
        controller.movePointer(to: end)
        #expect(controller.releaseShift() == .ignored)
        #expect(controller.selectedWindowIDs == [1])
        #expect(controller.endPointer(at: start, display: display, displayID: 1,
                                      shiftHeld: false) == .confirmed([1]))
        #expect(controller.selectedWindowIDs.isEmpty)
        #expect(!controller.isSelectingMultiple)
        #expect(controller.releaseShift() == .ignored)
    }

    @Test func desktopReleaseEndsMultiSelectionEvenWithNoWindows() {
        var controller = FinepinWindowSelectionController(targets: stackedTargets())
        let desktop = CGPoint(x: 10, y: 10)
        _ = controller.setShiftHeld(true)
        controller.beginPointer(at: desktop, display: display, displayID: 1, shiftHeld: true)
        #expect(controller.releaseShift() == .ignored)
        #expect(controller.endPointer(at: desktop, display: display, displayID: 1, shiftHeld: false) == .ignored)
        #expect(!controller.isSelectingMultiple)
        let point = CGPoint(x: 80, y: 50)
        controller.beginPointer(at: point, display: display, displayID: 1, shiftHeld: false)
        #expect(controller.endPointer(at: point, display: display, displayID: 1, shiftHeld: false) == .confirmed([1]))
    }

    @Test func shiftReleaseOnAnotherDisplayDefersAndKeepsTheOriginalGroup() {
        let primary = CGRect(x: 0, y: 0, width: 120, height: 180)
        var controller = selectingFrontWindow(on: primary)
        let secondary = CGRect(x: 120, y: 0, width: 120, height: 180)
        let point = CGPoint(x: 30, y: 70)
        controller.beginPointer(at: point, display: secondary, displayID: 2, shiftHeld: true)
        #expect(controller.setShiftHeld(false) == .ignored)
        #expect(controller.selectedWindowIDs == [1])
        #expect(controller.endPointer(at: point, display: secondary, displayID: 2,
                                      shiftHeld: false) == .confirmed([1]))
        #expect(controller.selection.displayID == nil)
    }

    @Test func pendingReleaseSurvivesAChangedTargetAndShiftRepress() {
        var controller = selectingFrontWindow()
        controller.beginPointer(at: CGPoint(x: 119, y: 50), display: display, displayID: 1, shiftHeld: true)
        #expect(controller.setShiftHeld(false, pointerIsDown: true) == .ignored)
        #expect(controller.setShiftHeld(true, pointerIsDown: true) == .ignored)
        #expect(controller.endPointer(at: CGPoint(x: 120, y: 50), display: display, displayID: 1,
                                      shiftHeld: true) == .confirmed([1]))
        #expect(controller.selectedWindowIDs.isEmpty)
    }

    private func selectingFrontWindow(on screen: CGRect? = nil) -> FinepinWindowSelectionController {
        var controller = FinepinWindowSelectionController(targets: stackedTargets())
        let point = CGPoint(x: 80, y: 50)
        controller.beginPointer(at: point, display: screen ?? display, displayID: 1, shiftHeld: true)
        #expect(controller.endPointer(at: point, display: screen ?? display, displayID: 1,
                                      shiftHeld: true) == .toggled([1]))
        return controller
    }

    private func stackedTargets() -> FinepinWindowTargets {
        FinepinWindowTargets(frontToBack: [
            .init(id: 1, bounds: front),
            .init(id: 2, bounds: back)
        ])
    }
}
