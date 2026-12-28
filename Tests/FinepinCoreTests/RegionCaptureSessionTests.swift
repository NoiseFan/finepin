import CoreGraphics
import Testing
@testable import FinepinCore

struct RegionCaptureSessionTests {
    private let display = DisplaySnapshot(identifier: "display-1",
                                          pixelWidth: 1_920,
                                          pixelHeight: 1_080,
                                          scale: 2)

    @Test func dragNeedsFourPointsAndBothDimensions() {
        #expect(RegionSelectionPolicy.acceptedDrag(from: .zero, to: CGPoint(x: 3.9, y: 0)) == nil)
        #expect(RegionSelectionPolicy.acceptedDrag(from: .zero, to: CGPoint(x: 4, y: 0)) == nil)
        #expect(RegionSelectionPolicy.acceptedDrag(from: .zero, to: CGPoint(x: 4, y: 1))
            == CGRect(x: 0, y: 0, width: 4, height: 1))
        #expect(RegionSelectionPolicy.acceptedDrag(from: CGPoint(x: 10, y: 10),
                                                   to: CGPoint(x: 6, y: 12))
            == CGRect(x: 6, y: 10, width: 4, height: 2))
        #expect(RegionSelectionPolicy.finalDragRect(from: .zero,
                                                    to: CGPoint(x: 1, y: 1),
                                                    wasDragging: true)
            == CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(!RegionSelectionPolicy.shouldTreatAsClick(from: .zero,
                                                          to: CGPoint(x: 1, y: 1),
                                                          wasDragging: true))
    }

    @Test func fullScreenRequiresNoButtonsAndNoModifiers() {
        #expect(RegionSelectionPolicy.allowsFullScreen(mouseButtonsDown: 0, hasModifier: false))
        #expect(!RegionSelectionPolicy.allowsFullScreen(mouseButtonsDown: 1, hasModifier: false))
        #expect(!RegionSelectionPolicy.allowsFullScreen(mouseButtonsDown: 0, hasModifier: true))
    }

    @Test func failureRetainsSelectionForRetryAndSuccessCommitsOutput() {
        var session = RegionCaptureSession()
        session.begin(display: display)
        let selection = LastSelection(
            display: display,
            rect: SelectionRect(x: 100, y: 120, width: 600, height: 400)
        )
        let didSelect = session.select(selection)
        #expect(didSelect)
        let didBeginSaving = session.beginSaving()
        #expect(didBeginSaving)
        let didFail = session.failSaving()
        #expect(didFail)
        #expect(session.canRetry)
        #expect(session.selection == selection)
        let didRetry = session.retrySaving()
        #expect(didRetry)
        #expect(session.phase == .saving(selection))
        let didSucceed = session.succeed(.pngSaved)
        #expect(didSucceed)
        #expect(session.phase == .succeeded(.pngSaved))
    }

    @Test func selectionCannotChangeWhileSavingButCanBeEditedAfterFailure() {
        var session = RegionCaptureSession()
        session.begin(display: display)
        let first = LastSelection(display: display,
                                  rect: SelectionRect(x: 1, y: 1, width: 10, height: 10))
        let second = LastSelection(display: display,
                                   rect: SelectionRect(x: 20, y: 20, width: 10, height: 10))
        let didSelectFirst = session.select(first)
        #expect(didSelectFirst)
        let didBeginSaving = session.beginSaving()
        #expect(didBeginSaving)
        let didSelectWhileSaving = session.select(second)
        #expect(!didSelectWhileSaving)
        let didFail = session.failSaving()
        #expect(didFail)
        let didSelectAfterFailure = session.select(second)
        #expect(didSelectAfterFailure)
        #expect(session.phase == .selected(second))
    }

    @Test func savingOutputRequiresSavingPhase() {
        var session = RegionCaptureSession()
        session.begin(display: display)
        let selection = LastSelection(display: display,
                                      rect: SelectionRect(x: 1, y: 1, width: 10, height: 10))
        let didSelect = session.select(selection)
        #expect(didSelect)
        let didSucceed = session.succeed(.pngSaved)
        #expect(!didSucceed)
        #expect(session.phase == .selected(selection))
    }

    @Test func invalidOrEmptySelectionCannotEnterSaving() {
        var session = RegionCaptureSession()
        session.begin(display: display)
        let didSelect = session.select(LastSelection(display: display,
                                                     rect: SelectionRect(x: 0, y: 0, width: 0, height: 20)))
        #expect(!didSelect)
        let didBeginSaving = session.beginSaving()
        #expect(!didBeginSaving)
    }

    @Test func cancellationDropsTheSelectionAndResetReturnsToIdle() {
        var session = RegionCaptureSession()
        session.begin(display: display)
        let selection = LastSelection(
            display: display,
            rect: SelectionRect(x: 1, y: 1, width: 10, height: 10)
        )
        let didSelect = session.select(selection)
        #expect(didSelect)
        session.cancel()
        #expect(session.phase == .cancelled)
        #expect(session.selection == nil)
        session.reset()
        #expect(session.phase == .idle)
    }

    @Test func cancellingTheSavePanelKeepsTheSelectionEditable() {
        var session = RegionCaptureSession()
        session.begin(display: display)
        let selection = LastSelection(display: display,
                                      rect: SelectionRect(x: 1, y: 1, width: 10, height: 10))
        let didSelect = session.select(selection)
        #expect(didSelect)
        let didBeginSaving = session.beginSaving()
        #expect(didBeginSaving)
        session.cancelSaving()
        #expect(session.phase == .selected(selection))
        let didRetry = session.beginSaving()
        #expect(didRetry)
    }
}
