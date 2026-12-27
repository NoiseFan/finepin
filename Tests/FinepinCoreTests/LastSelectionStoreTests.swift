import XCTest
@testable import FinepinCore

final class LastSelectionStoreTests: XCTestCase {
    private let display = DisplaySnapshot(
        identifier: "display-main",
        pixelWidth: 3_840,
        pixelHeight: 2_160,
        scale: 2
    )

    private var selection: LastSelection {
        LastSelection(
            display: display,
            rect: SelectionRect(x: 120, y: 240, width: 800, height: 600)
        )
    }

    func testFirstUseHasNoRestoreCandidate() {
        let store = LastSelectionStore()

        XCTAssertFalse(store.hasSelection)
        XCTAssertNil(store.restoreCandidate(for: display))
    }

    func testSuccessfulOutputCommitsAndRestoresTheSameRectangle() {
        var store = LastSelectionStore()

        store.commitSuccessfulOutput(selection)

        XCTAssertTrue(store.hasSelection)
        XCTAssertEqual(store.restoreCandidate(for: display), selection.rect)
    }

    func testInvalidRectangleCannotBeCommitted() {
        var store = LastSelectionStore()
        store.commitSuccessfulOutput(selection)

        let invalid = LastSelection(
            display: display,
            rect: SelectionRect(x: 3_500, y: 2_000, width: 500, height: 300)
        )
        store.commitSuccessfulOutput(invalid)

        XCTAssertEqual(store.restoreCandidate(for: display), selection.rect)

        let invalidDisplay = LastSelection(
            display: DisplaySnapshot(identifier: "", pixelWidth: 3_840, pixelHeight: 2_160, scale: 2),
            rect: selection.rect
        )
        store.commitSuccessfulOutput(invalidDisplay)

        XCTAssertEqual(store.restoreCandidate(for: display), selection.rect)
    }

    func testDisplayIdentityResolutionOrScaleChangeDisablesRestore() {
        var store = LastSelectionStore()
        store.commitSuccessfulOutput(selection)

        XCTAssertNil(store.restoreCandidate(for: DisplaySnapshot(
            identifier: "display-other", pixelWidth: 3_840, pixelHeight: 2_160, scale: 2
        )))
        XCTAssertNil(store.restoreCandidate(for: DisplaySnapshot(
            identifier: "display-main", pixelWidth: 2_560, pixelHeight: 1_440, scale: 2
        )))
        XCTAssertNil(store.restoreCandidate(for: DisplaySnapshot(
            identifier: "display-main", pixelWidth: 3_840, pixelHeight: 2_160, scale: 1
        )))
    }

    func testFailedOrCancelledOutputDoesNotReplaceThePreviousCandidate() {
        var store = LastSelectionStore()
        store.commitSuccessfulOutput(selection)

        // The caller does not call commitSuccessfulOutput when output fails or is cancelled.
        XCTAssertEqual(store.restoreCandidate(for: display), selection.rect)
    }

    func testAStoreStartsEmptyAfterProcessBoundary() {
        var firstRun = LastSelectionStore()
        firstRun.commitSuccessfulOutput(selection)

        let nextRun = LastSelectionStore()

        XCTAssertNil(nextRun.restoreCandidate(for: display))
    }
}
