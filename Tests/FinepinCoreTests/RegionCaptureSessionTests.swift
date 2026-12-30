import CoreGraphics
import Testing
@testable import FinepinCore

struct RegionCaptureSessionTests {
    private let display = DisplaySnapshot(identifier: "display-1",
                                          pixelWidth: 1_920,
                                          pixelHeight: 1_080,
                                          scale: 2)

    @Test func confirmedRegionSurvivesCancellationAndFailedOutput() {
        var session = RegionCaptureSession()
        let first = LastSelection(display: display, rect: .init(x: 8, y: 10, width: 50, height: 20))
        let next = LastSelection(display: display, rect: .init(x: 60, y: 35, width: 41, height: 31))
        session.begin(display: display)
        session.select(first)
        session.cancel()
        session.reset()
        session.begin(display: display)
        #expect(session.restoreCandidate(for: display) == first.rect)

        session.select(first)
        session.beginSaving()
        session.succeed(.pngSaved)
        session.reset()
        session.begin(display: display)
        session.select(next)
        #expect(session.restoreCandidate(for: display) == nil)
        session.beginSaving()
        session.cancelSaving()
        #expect(session.selection == next)
        session.beginSaving()
        session.failSaving()
        #expect(session.canRetry)
        session.cancel()
        session.reset()
        session.begin(display: display)
        #expect(session.restoreCandidate(for: display) == next.rect)
    }

    @Test func previewsInvalidSelectionsAndLateCompletionCannotReplaceHistory() {
        var session = RegionCaptureSession()
        let region = LastSelection(display: display, rect: .init(x: 80, y: 44, width: 201, height: 87))
        let preview = LastSelection(display: display, rect: .init(x: 10, y: 40, width: 120, height: 93))
        session.begin(display: display)
        session.select(preview, isPreview: true)
        session.cancel()
        session.begin(display: display)
        #expect(session.restoreCandidate(for: display) == nil)

        session.select(region)
        session.select(preview, isPreview: true)
        #expect(session.selection == preview)
        session.cancel()
        session.reset()
        session.begin(display: display)
        let invalid = session.select(LastSelection(display: display, rect: .init(x: -1, y: 0, width: 1, height: 2)))
        let late = session.succeed(.copiedToClipboard)
        #expect(!invalid && !late)
        #expect(session.restoreCandidate(for: display) == region.rect)
    }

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
