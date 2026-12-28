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

    func testLatestSuccessfulOutputReplacesThePreviousDisplayAndCanTouchCanvasEdges() {
        var store = LastSelectionStore()
        store.commitSuccessfulOutput(selection)
        let other = DisplaySnapshot(identifier: "other", pixelWidth: 900, pixelHeight: 600, scale: 1.5)
        let full = SelectionRect(x: 0, y: 0, width: 900, height: 600)
        store.commitSuccessfulOutput(LastSelection(display: other, rect: full))

        XCTAssertNil(store.restoreCandidate(for: display))
        XCTAssertEqual(store.restoreCandidate(for: other), full)
        let corner = SelectionRect(x: 899, y: 599, width: 1, height: 1)
        store.commitSuccessfulOutput(LastSelection(display: other, rect: corner))
        XCTAssertEqual(store.restoreCandidate(for: other), corner)
    }

    func testInvalidRectanglesCannotReplaceAValidCandidate() {
        let invalid: [SelectionRect] = [
            .init(x: -1, y: 0, width: 1, height: 1),
            .init(x: 0, y: -1, width: 1, height: 1),
            .init(x: 3_839, y: 0, width: 2, height: 1),
            .init(x: 0, y: 2_159, width: 1, height: 2),
            .init(x: 3_840, y: 0, width: .leastNonzeroMagnitude, height: 1),
            .init(x: 0, y: 2_160, width: 1, height: .leastNonzeroMagnitude),
            .init(x: .greatestFiniteMagnitude, y: 0, width: .greatestFiniteMagnitude, height: 1),
            .init(x: 0, y: 0, width: 0, height: 1),
            .init(x: 0, y: 0, width: 1, height: 0),
            .init(x: 0, y: 0, width: -1, height: 1),
            .init(x: 0, y: 0, width: 1, height: -1),
            .init(x: .nan, y: 0, width: 1, height: 1),
            .init(x: 0, y: .infinity, width: 1, height: 1),
            .init(x: 0, y: 0, width: -.infinity, height: 1),
            .init(x: 0, y: 0, width: 1, height: .nan)
        ]
        for rect in invalid {
            var store = LastSelectionStore()
            store.commitSuccessfulOutput(selection)
            store.commitSuccessfulOutput(LastSelection(display: display, rect: rect))
            XCTAssertEqual(store.restoreCandidate(for: display), selection.rect, "Rejected rectangle: \(rect)")
        }
    }

    func testInvalidDisplayCannotReplaceAValidCandidate() {
        var store = LastSelectionStore()
        store.commitSuccessfulOutput(selection)
        var invalid = [
            DisplaySnapshot(identifier: "", pixelWidth: 3_840, pixelHeight: 2_160, scale: 2),
            DisplaySnapshot(identifier: "main", pixelWidth: 0, pixelHeight: 2_160, scale: 2),
            DisplaySnapshot(identifier: "main", pixelWidth: 3_840, pixelHeight: 0, scale: 2)
        ]
        for scale in [0, -1, Double.nan, .infinity, -.infinity] {
            invalid.append(DisplaySnapshot(identifier: "main", pixelWidth: 3_840, pixelHeight: 2_160, scale: scale))
        }
        for snapshot in invalid {
            store.commitSuccessfulOutput(LastSelection(display: snapshot, rect: selection.rect))
            XCTAssertNil(store.restoreCandidate(for: snapshot))
            XCTAssertEqual(store.restoreCandidate(for: display), selection.rect)
        }
    }

    func testDisplayIdentityResolutionOrScaleChangeDisablesRestore() {
        var store = LastSelectionStore()
        store.commitSuccessfulOutput(selection)

        XCTAssertNil(store.restoreCandidate(for: DisplaySnapshot(
            identifier: "display-other", pixelWidth: 3_840, pixelHeight: 2_160, scale: 2
        )))
        XCTAssertNil(store.restoreCandidate(for: DisplaySnapshot(
            identifier: "display-main", pixelWidth: 2_560, pixelHeight: 2_160, scale: 2
        )))
        XCTAssertNil(store.restoreCandidate(for: DisplaySnapshot(
            identifier: "display-main", pixelWidth: 3_840, pixelHeight: 1_440, scale: 2
        )))
        XCTAssertNil(store.restoreCandidate(for: DisplaySnapshot(
            identifier: "display-main", pixelWidth: 3_840, pixelHeight: 2_160, scale: 1
        )))
        XCTAssertEqual(store.restoreCandidate(for: display), selection.rect)
    }

    func testFailedOrCancelledOutputDoesNotReplaceThePreviousCandidate() {
        var store = LastSelectionStore()
        store.recordOutput(.cancelled)
        store.recordOutput(.failed)
        XCTAssertFalse(store.hasSelection)
        store.recordOutput(.succeeded(selection))
        store.recordOutput(.failed)
        XCTAssertEqual(store.restoreCandidate(for: display), selection.rect)
        store.recordOutput(.cancelled)
        XCTAssertEqual(store.restoreCandidate(for: display), selection.rect)
    }

    func testClearRemovesTheRecordAndAllowsANewCommit() {
        var store = LastSelectionStore()
        store.commitSuccessfulOutput(selection)
        store.clear()
        XCTAssertFalse(store.hasSelection)
        XCTAssertNil(store.restoreCandidate(for: display))
        store.commitSuccessfulOutput(selection)
        XCTAssertEqual(store.restoreCandidate(for: display), selection.rect)
    }

    func testNewStoreDoesNotInheritThePreviousRun() {
        var firstRun = LastSelectionStore()
        firstRun.commitSuccessfulOutput(selection)

        let nextRun = LastSelectionStore()

        XCTAssertNil(nextRun.restoreCandidate(for: display))
    }
}
