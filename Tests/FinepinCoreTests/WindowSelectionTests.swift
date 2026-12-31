import CoreGraphics
import Testing
@testable import FinepinCore

struct WindowSelectionTests {
    private let display = CGRect(x: 0, y: 0, width: 240, height: 180)
    private let front = CGRect(x: 30, y: 30, width: 90, height: 70)
    private let back = CGRect(x: 70, y: 40, width: 100, height: 90)

    @Test func quartzWindowBoundsConvertToAppKitBottomLeftCoordinates() {
        let quartz = CGRect(x: 100, y: 400, width: 600, height: 300)
        #expect(FinepinWindowCoordinates.appKitBounds(fromQuartzBounds: quartz,
                                                       primaryDisplayMaxY: 2160)
                == CGRect(x: 100, y: 1460, width: 600, height: 300))
    }

    @Test func quartzWindowBoundsConvertWithinSecondaryDisplayCoordinates() {
        let quartzDisplay = CGRect(x: 3840, y: -1200, width: 2560, height: 1200)
        let appKitDisplay = CGRect(x: 3840, y: 2160, width: 1280, height: 600)
        let quartz = CGRect(x: 3960, y: -900, width: 400, height: 300)
        #expect(FinepinWindowCoordinates.appKitBounds(fromQuartzBounds: quartz,
                                                       quartzDisplayBounds: quartzDisplay,
                                                       appKitDisplayFrame: appKitDisplay)
                == CGRect(x: 3900, y: 2460, width: 200, height: 150))
    }

    @Test func quartzWindowBoundsCrossingDisplaysConvertEachSegmentAtItsDisplayScale() {
        let spaces = [
            FinepinWindowCoordinates.DisplaySpace(
                quartzBounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080)),
            FinepinWindowCoordinates.DisplaySpace(
                quartzBounds: CGRect(x: 1920, y: -1200, width: 2560, height: 1200),
                appKitFrame: CGRect(x: 1920, y: 1080, width: 1280, height: 600))
        ]
        let quartzWindow = CGRect(x: 1800, y: -100, width: 400, height: 300)
        #expect(FinepinWindowCoordinates.appKitBounds(fromQuartzBounds: quartzWindow,
                                                       spaces: spaces)
                == CGRect(x: 1800, y: 880, width: 260, height: 250))
    }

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

    @Test(arguments: [true, false])
    func floatingPanelClickKeepsWaiting(overWindow: Bool) {
        let panel = FinepinWindowTargets.Entry(id: 1, bounds: front, blockingSurface: true)
        let window = FinepinWindowTargets.Entry(id: 2, bounds: back)
        let covered = CGPoint(x: overWindow ? 80 : 50, y: 60)
        let exposed = CGPoint(x: 150, y: 70)
        let uncovered = FinepinWindowTargets(frontToBack: [window])
        #expect(uncovered.target(at: covered, from: display) == (overWindow ? .window(2) : .desktop))

        var picker = FinepinWindowSelectionController(targets: .init(frontToBack: [panel, window]))
        picker.updatePointer(at: exposed, display: display, displayID: 1)
        #expect(picker.highlights(on: display, displayID: 1).hovered == back)
        picker.updatePointer(at: covered, display: display, displayID: 1)
        #expect(picker.highlights(on: display, displayID: 1).hovered == nil)
        picker.beginPointer(at: covered, display: display, displayID: 1, shiftHeld: false)
        #expect(picker.endPointer(at: covered, display: display, displayID: 1, shiftHeld: false) == .ignored)
        #expect(picker.selectedWindowIDs.isEmpty)
        #expect(picker.highlights(on: display, displayID: 1).hovered == nil)

        picker.updatePointer(at: exposed, display: display, displayID: 1)
        #expect(picker.highlights(on: display, displayID: 1).hovered == back)
        picker.beginPointer(at: exposed, display: display, displayID: 1, shiftHeld: false)
        #expect(picker.endPointer(at: exposed, display: display, displayID: 1, shiftHeld: false)
                == .confirmed([2], displayID: 1))
    }

    @Test func releaseOverAdjacentWindowBelowThresholdImmediatelyHoversIt() {
        let adjacent = back.offsetBy(dx: front.maxX - back.minX, dy: 0)
        var picker = FinepinWindowSelectionController(targets: .init(frontToBack: [
            .init(id: 1, bounds: front), .init(id: 2, bounds: adjacent)
        ]))
        let start = CGPoint(x: 119, y: 70)
        let end = CGPoint(x: 122, y: 71)
        picker.updatePointer(at: start, display: display, displayID: 1)
        #expect(picker.highlights(on: display, displayID: 1).hovered == front)
        picker.beginPointer(at: start, display: display, displayID: 1, shiftHeld: false)
        #expect(picker.movePointer(to: end, displayID: 1) == nil)
        #expect(picker.endPointer(at: end, display: display, displayID: 1, shiftHeld: false) == .ignored)
        #expect(picker.selectedWindowIDs.isEmpty)
        #expect(picker.highlights(on: display, displayID: 1).hovered == adjacent)
    }

    @Test(arguments: [CGPoint(x: 124, y: 96), CGPoint(x: 116, y: 104)])
    func singleAxisDragRestoresHoverAtRelease(end: CGPoint) {
        var picker = FinepinWindowSelectionController(targets: stackedTargets())
        let start = CGPoint(x: 116, y: 96)
        picker.updatePointer(at: start, display: display, displayID: 1)
        #expect(picker.highlights(on: display, displayID: 1).hovered == front)
        picker.beginPointer(at: start, display: display, displayID: 1, shiftHeld: false)
        let empty = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
        #expect(picker.movePointer(to: end, displayID: 1) == empty)
        #expect(picker.highlights(on: display, displayID: 1).hovered == nil)
        // The overlay clears the selection when the controller returns an empty region.
        #expect(picker.endPointer(at: end, display: display, displayID: 1, shiftHeld: false) == .region(empty))
        #expect(picker.selectedWindowIDs.isEmpty)
        #expect(picker.highlights(on: display, displayID: 1).hovered == back)
    }

    @Test func displaySizedDockOnlyBlocksTheReservedScreenEdges() {
        let screen = CGRect(x: -240, y: 10, width: 240, height: 180)
        let workArea = CGRect(x: -220, y: 30, width: 220, height: 145)
        let targets = FinepinWindowTargets(frontToBack: [
            .init(id: 1, bounds: screen, blockingSurface: true, passThroughAreas: [workArea]),
            .init(id: 2, bounds: screen)
        ])
        #expect(targets.target(at: CGPoint(x: 80, y: 50), from: screen) == .window(2))
        #expect(targets.target(at: CGPoint(x: 10, y: 50), from: screen) == .blocked)
        #expect(targets.target(at: CGPoint(x: 80, y: 10), from: screen) == .blocked)
        #expect(targets.target(at: CGPoint(x: 80, y: 170), from: screen) == .blocked)
    }

    @Test func invisibleAndExcludedWindowsDoNotObscureTheFrozenStack() {
        let point = CGPoint(x: 80, y: 50)
        var targets = FinepinWindowTargets(frontToBack: [
            .init(id: 1, bounds: front, visible: false),
            .init(id: 2, bounds: front, excluded: true),
            .init(id: 4, bounds: front, minimized: true),
            .init(id: 5, bounds: front, fullyTransparent: true, blockingSurface: true),
            .init(id: 3, bounds: back)
        ])
        #expect(targets.target(at: point, from: display) == .window(3))
        #expect(targets.highlight(at: point, on: display) == back)
        targets.exclude(3)
        #expect(targets.target(at: point, from: display) == .desktop)
        #expect(targets.highlight(at: point, on: display) == nil)
    }

    @Test func undersizedVisibleWindowsBlockBothTheBackWindowAndDesktop() {
        for size in [CGSize(width: 39, height: 60), CGSize(width: 60, height: 39)] {
            let bounds = CGRect(origin: CGPoint(x: 60, y: 40), size: size)
            let targets = FinepinWindowTargets(frontToBack: [
                .init(id: 1, bounds: bounds), .init(id: 2, bounds: back)
            ])
            for point in [CGPoint(x: 80, y: 50), CGPoint(x: 65, y: 50)] {
                #expect(targets.target(at: point, from: display) == .blocked)
                #expect(targets.highlight(at: point, on: display) == nil)
            }
        }
    }

    @Test func frozenHighlightsClipToDisplayLocalCoordinatesInBackToFrontOrder() {
        let secondary = CGRect(x: 100, y: 20, width: 120, height: 80)
        let targets = stackedTargets()
        let point = CGPoint(x: 0, y: 30)
        #expect(targets.target(at: point, from: secondary) == .window(1))
        let clippedFront = CGRect(x: 0, y: 10, width: 20, height: 70)
        #expect(targets.highlight(at: point, on: secondary) == clippedFront)
        #expect(targets.highlights(for: [1, 2], on: secondary) == [
            CGRect(x: 0, y: 20, width: 70, height: 60), clippedFront
        ])
    }

    @Test func hoverAndShiftPreviewOnlyTheCorrectPartOfASpanningWindow() {
        let second = display.offsetBy(dx: display.width, dy: 0)
        let spanning = CGRect(x: 180, y: 40, width: 180, height: 100)
        let left = CGRect(x: 180, y: 40, width: 60, height: 100)
        let right = CGRect(x: 0, y: 40, width: 120, height: 100)
        var picker = FinepinWindowSelectionController(targets: .init(frontToBack: [
            .init(id: 1, bounds: front), .init(id: 2, bounds: spanning)
        ]))
        let end = CGPoint(x: 239, y: 60)
        let start = CGPoint(x: 0, y: 60)
        picker.updatePointer(at: end, display: display, displayID: 1)
        #expect(picker.highlights(on: display, displayID: 1).hovered == left)
        #expect(picker.highlights(on: second, displayID: 2).hovered == nil)
        picker.updatePointer(at: start, display: second, displayID: 2)
        #expect(picker.highlights(on: display, displayID: 1).hovered == nil)
        #expect(picker.highlights(on: second, displayID: 2).hovered == right)
        picker.beginPointer(at: end, display: display, displayID: 1, shiftHeld: true)
        _ = picker.endPointer(at: end, display: display, displayID: 1, shiftHeld: true)
        picker.updatePointer(at: end, display: display, displayID: 1)
        #expect(picker.highlights(on: display, displayID: 1).selected == [left])
        #expect(picker.highlights(on: display, displayID: 1).hovered == nil)
        picker.updatePointer(at: start, display: second, displayID: 2)
        #expect(picker.highlights(on: second, displayID: 2).selected.isEmpty)
        #expect(picker.highlights(on: second, displayID: 2).hovered == nil)
        picker.updatePointer(at: CGPoint(x: 60, y: 60), display: display, displayID: 1)
        #expect(picker.highlights(on: display, displayID: 1).hovered == front)
        picker.exclude(1)
        #expect(picker.highlights(on: display, displayID: 1).hovered == nil)
        #expect(picker.highlights(on: display, displayID: 1).selected == [left])
        picker.exclude(2)
        #expect(picker.highlights(on: display, displayID: 1).selected.isEmpty)
    }

    @Test func candidateThresholdUsesBothWindowSides() {
        let narrow = FinepinWindowTargets.Entry(id: 1, bounds: CGRect(x: 0, y: 0, width: 39, height: 60))
        let wide = FinepinWindowTargets.Entry(id: 2, bounds: CGRect(x: 50, y: 0, width: 40, height: 60))
        #expect(!narrow.isSelectable)
        #expect(wide.isSelectable)
        #expect(!FinepinWindowTargets.Entry(id: 3, bounds: CGRect(x: 0, y: 0, width: 60, height: 39)).isSelectable)
        #expect(FinepinWindowTargets.Entry(id: 4, bounds: CGRect(x: 0, y: 0, width: 60, height: 40)).isSelectable)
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
        #expect(controller.releaseShift() == .confirmed([2], displayID: 1))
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
        let point = CGPoint(x: 80, y: 50)
        controller.beginPointer(at: point, display: secondary, displayID: 2, shiftHeld: true)
        #expect(controller.endPointer(at: point, display: secondary, displayID: 2, shiftHeld: true) == .toggled([2]))
        #expect(controller.releaseShift() == .confirmed([2], displayID: 2))
        controller.beginPointer(at: point, display: secondary, displayID: 2, shiftHeld: false)
        #expect(controller.endPointer(at: point, display: secondary, displayID: 2,
                                      shiftHeld: false) == .confirmed([2], displayID: 2))
    }

    @Test func dragPastThresholdDoesNotToggleOrConfirmAWindow() {
        var controller = FinepinWindowSelectionController(targets: stackedTargets())
        _ = controller.setShiftHeld(true)
        controller.beginPointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1, shiftHeld: true)
        controller.movePointer(to: CGPoint(x: 84, y: 50), displayID: 1)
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
                                      shiftHeld: false) == .confirmed([1], displayID: 1))
    }

    @Test func shiftPressedDuringAnOrdinaryGestureDoesNotAffectTheNextGesture() {
        var controller = FinepinWindowSelectionController(targets: stackedTargets())
        controller.beginPointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1, shiftHeld: false)
        _ = controller.setShiftHeld(true, pointerIsDown: true)
        _ = controller.setShiftHeld(false, pointerIsDown: true)
        #expect(controller.endPointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1,
                                      shiftHeld: false) == .confirmed([1], displayID: 1))

        _ = controller.setShiftHeld(true)
        controller.beginPointer(at: CGPoint(x: 150, y: 70), display: display, displayID: 1, shiftHeld: true)
        #expect(controller.endPointer(at: CGPoint(x: 150, y: 70), display: display, displayID: 1,
                                      shiftHeld: true) == .toggled([2]))
    }

    @Test func onlyMouseUpRoundsClippedDimensionsFromTheFixedCorner() {
        var picker = FinepinWindowSelectionController(targets: .init(frontToBack: []))
        let start = CGPoint(x: 120, y: 80)
        for dx: CGFloat in [-40.5, 40.5] {
            for dy: CGFloat in [-21.25, 21.25] {
                let end = CGPoint(x: start.x + dx, y: start.y + dy)
                picker.beginPointer(at: start, display: display, displayID: 1, shiftHeld: false)
                #expect(picker.movePointer(to: end, displayID: 1)?.size == CGSize(width: 40.5, height: 21.25))
                let expected = CGRect(x: dx < 0 ? 79 : 120, y: dy < 0 ? 59 : 80, width: 41, height: 21)
                #expect(picker.endPointer(at: end, display: display, displayID: 1, shiftHeld: false) == .region(expected))
            }
        }
        picker.beginPointer(at: start, display: display, displayID: 1, shiftHeld: false)
        #expect(picker.endPointer(at: CGPoint(x: 280, y: 79.9), display: display, displayID: 1, shiftHeld: false)
            == .region(CGRect(x: 120, y: 79, width: 120, height: 1)))
    }

    @Test func ordinaryDragStartsAtMouseDownEvenOverBlockedWindows() {
        let start = CGPoint(x: 80, y: 50)
        let end = CGPoint(x: 60, y: 80)
        let region = CGRect(x: 60, y: 50, width: 20, height: 30)
        let blocked = FinepinWindowTargets(frontToBack: [.init(id: 3, bounds: front, blockingSurface: true)])
        for targets in [stackedTargets(), blocked, FinepinWindowTargets(frontToBack: [])] {
            var controller = FinepinWindowSelectionController(targets: targets)
            controller.beginPointer(at: start, display: display, displayID: 1, shiftHeld: false)
            #expect(controller.movePointer(to: end, displayID: 2) == nil)
            #expect(controller.movePointer(to: end, displayID: 1) == region)
            #expect(controller.endPointer(at: end, display: display, displayID: 1, shiftHeld: false)
                    == .region(region))
        }
    }

    @Test func mouseUpChecksDistanceEvenWithoutMoveEvents() {
        var controller = FinepinWindowSelectionController(targets: stackedTargets())
        let start = CGPoint(x: 80, y: 50)
        controller.beginPointer(at: start, display: display, displayID: 1, shiftHeld: false)
        #expect(controller.endPointer(at: CGPoint(x: 84, y: 50), display: display, displayID: 1,
                                      shiftHeld: false) == .region(CGRect(x: 80, y: 50, width: 4, height: 0)))
        controller.beginPointer(at: start, display: display, displayID: 1, shiftHeld: false)
        #expect(controller.endPointer(at: CGPoint(x: 83, y: 53), display: display, displayID: 1,
                                      shiftHeld: false) == .region(CGRect(x: 80, y: 50, width: 3, height: 3)))
        controller.beginPointer(at: start, display: display, displayID: 1, shiftHeld: false)
        #expect(controller.endPointer(at: CGPoint(x: 83.9, y: 50), display: display, displayID: 1,
                                      shiftHeld: false) == .confirmed([1], displayID: 1))
    }

    @Test func reachingFourPointsLatchesTheDragEvenWhenReturningToTheOrigin() {
        let start = CGPoint(x: 80, y: 50)
        var controller = FinepinWindowSelectionController(targets: stackedTargets())
        for delta in [0, 1] {
            controller.beginPointer(at: start, display: display, displayID: 1, shiftHeld: false)
            _ = controller.setShiftHeld(true)
            controller.movePointer(to: CGPoint(x: 84, y: 50), displayID: 1)
            let end = CGPoint(x: 80 + delta, y: 50 + delta)
            #expect(controller.endPointer(at: end, display: display, displayID: 1, shiftHeld: true)
                    == .region(CGRect(x: 80, y: 50, width: delta, height: delta)))
            if delta == 0 { #expect(controller.hoveredWindowID == 1) }
        }
    }

    @Test func anOrdinaryDesktopClickReleasesThePointerForSubsequentHover() {
        var controller = FinepinWindowSelectionController(targets: stackedTargets())
        let point = CGPoint(x: 10, y: 10)
        controller.beginPointer(at: point, display: display, displayID: 1, shiftHeld: false)
        #expect(controller.endPointer(at: point, display: display, displayID: 1, shiftHeld: false)
                == .desktop(point))
        controller.updatePointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1)
        #expect(controller.hoveredWindowID == 1)
    }

    @Test func shiftDragNeverTogglesAndReleaseConfirmsOnlyThePriorSelection() {
        var controller = selectingFrontWindow()
        let start = CGPoint(x: 150, y: 70)
        let end = CGPoint(x: 150, y: 74)
        controller.beginPointer(at: start, display: display, displayID: 1, shiftHeld: true)
        #expect(controller.endPointer(at: end, display: display, displayID: 1, shiftHeld: true) == .ignored)
        #expect(controller.selectedWindowIDs == [1])

        controller.beginPointer(at: start, display: display, displayID: 1, shiftHeld: true)
        #expect(controller.movePointer(to: end, displayID: 1) == nil)
        #expect(controller.releaseShift() == .ignored)
        #expect(controller.selectedWindowIDs == [1])
        #expect(controller.endPointer(at: start, display: display, displayID: 1,
                                      shiftHeld: false) == .confirmed([1], displayID: 1))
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
        #expect(controller.endPointer(at: point, display: display, displayID: 1, shiftHeld: false) == .confirmed([1], displayID: 1))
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
                                      shiftHeld: false) == .confirmed([1], displayID: 1))
        #expect(controller.selection.displayID == nil)
    }

    @Test func pendingReleaseSurvivesAChangedTargetAndShiftRepress() {
        var controller = selectingFrontWindow()
        controller.beginPointer(at: CGPoint(x: 119, y: 50), display: display, displayID: 1, shiftHeld: true)
        #expect(controller.setShiftHeld(false, pointerIsDown: true) == .ignored)
        #expect(controller.setShiftHeld(true, pointerIsDown: true) == .ignored)
        #expect(controller.endPointer(at: CGPoint(x: 120, y: 50), display: display, displayID: 1,
                                      shiftHeld: true) == .confirmed([1], displayID: 1))
        #expect(controller.selectedWindowIDs.isEmpty)
    }

    @Test func closingASelectedWindowRejectsTheWholeGroupAndAllowsRetry() {
        var controller = selectingFrontWindow()
        let exposed = CGPoint(x: 150, y: 70)
        controller.beginPointer(at: exposed, display: display, displayID: 1, shiftHeld: true)
        #expect(controller.endPointer(at: exposed, display: display, displayID: 1,
                                      shiftHeld: true) == .toggled([1, 2]))
        controller.exclude(1)
        controller.exclude(1)
        #expect(controller.releaseShift() == .selectionFailed)
        #expect(controller.selectedWindowIDs.isEmpty)
        #expect(controller.selection.displayID == nil)
        #expect(!controller.isSelectingMultiple)
        #expect(controller.releaseShift() == .ignored)

        let overlap = CGPoint(x: 80, y: 50)
        controller.updatePointer(at: overlap, display: display, displayID: 1)
        #expect(controller.hoveredWindowID == 2)
        controller.beginPointer(at: overlap, display: display, displayID: 1, shiftHeld: false)
        #expect(controller.endPointer(at: overlap, display: display, displayID: 1, shiftHeld: false) == .confirmed([2], displayID: 1))
    }

    @Test func excludingTwoClosedWindowsKeepsBothOutOfTheRetryCandidates() {
        var controller = selectingFrontWindow()
        controller.exclude(1)
        controller.exclude(2)

        #expect(controller.releaseShift() == .selectionFailed)
        #expect(controller.selectedWindowIDs.isEmpty)
        controller.updatePointer(at: CGPoint(x: 80, y: 50), display: display, displayID: 1)
        #expect(controller.hoveredWindowID == nil)
    }

    @Test func closingAnUnselectedCandidateClearsHoverWithoutInvalidatingTheGroup() {
        var controller = selectingFrontWindow()
        let point = CGPoint(x: 150, y: 70)
        controller.updatePointer(at: point, display: display, displayID: 1)
        #expect(controller.hoveredWindowID == 2)
        controller.exclude(2)
        #expect(controller.hoveredWindowID == nil)
        #expect(controller.setShiftHeld(false) == .confirmed([1], displayID: 1))
    }

    @Test func closingAWindowDuringDeferredConfirmationCannotProduceAPartialResult() {
        var controller = selectingFrontWindow()
        let point = CGPoint(x: 150, y: 70)
        controller.beginPointer(at: point, display: display, displayID: 1, shiftHeld: true)
        #expect(controller.releaseShift() == .ignored)
        controller.exclude(1)
        #expect(controller.endPointer(at: point, display: display, displayID: 1, shiftHeld: false) == .selectionFailed)
        #expect(controller.selectedWindowIDs.isEmpty)
        #expect(!controller.isSelectingMultiple)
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
