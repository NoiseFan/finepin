import XCTest
@testable import FinepinCore

final class EditorHandoffCoordinatorTests: XCTestCase {
    private let sessionID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let style = try! AnnotationHandoff.Style(tool: .arrow, colorHex: "#123456", fontSize: 24)
    private let textStyle = try! AnnotationHandoff.Style(tool: .text, colorHex: "#ABCDEF", fontSize: 18)
    private let history = try! AnnotationHandoff.History(
        revision: 8, undoCount: 3, redoCount: 2, encodedAnnotations: Data([1, 2, 3])
    )
    private let imageSize = try! AnnotationHandoff.PixelSize(width: 1600, height: 900)
    private let selection = try! AnnotationHandoff.PixelRect(x: 100, y: 80, width: 800, height: 600)

    private func handoff(draft: AnnotationHandoff.Draft? = nil,
                         source: AnnotationHandoff.Surface = .quickActions,
                         destination: AnnotationHandoff.Surface = .editor) throws -> AnnotationHandoff {
        try AnnotationHandoff(
            sessionID: sessionID,
            source: source,
            destination: destination,
            imageSize: imageSize,
            selection: selection,
            history: history,
            draft: draft,
            style: draft == nil ? style : textStyle,
            focus: draft == nil ? .canvas : .annotationInput
        )
    }

    func testValidCanvasHandoffBecomesReadyAndRetainsTheFrozenPayload() throws {
        let input = try handoff()
        var coordinator = EditorHandoffCoordinator()

        let outcome = coordinator.transition(input)

        XCTAssertEqual(outcome, .ready(input))
        XCTAssertEqual(coordinator.phase, .ready(sessionID: sessionID))
        if case let .ready(retained) = outcome {
            XCTAssertEqual(retained.selection, selection)
            XCTAssertEqual(retained.history, history)
            XCTAssertEqual(retained.style, style)
            XCTAssertNil(retained.draft)
            XCTAssertEqual(retained.focus, .canvas)
        } else {
            XCTFail("valid handoff did not become ready")
        }
    }

    func testValidDraftHandoffRetainsDraftStyleAndInputFocus() throws {
        let draft = try AnnotationHandoff.Draft(
            annotationID: UUID(uuidString: "22222222-2222-2222-2222-222222222222"),
            text: "A😀B", cursorOffset: 3, selectionStart: 1, selectionLength: 2, style: textStyle
        )
        var coordinator = EditorHandoffCoordinator()

        let outcome = coordinator.transition(try handoff(draft: draft))

        XCTAssertEqual(outcome, .ready(try handoff(draft: draft)))
        XCTAssertEqual(coordinator.phase, .ready(sessionID: sessionID))
        if case let .ready(retained) = outcome {
            XCTAssertEqual(retained.draft, draft)
            XCTAssertEqual(retained.focus, .annotationInput)
        } else {
            XCTFail("draft handoff did not become ready")
        }
    }

    func testASecondTransitionIsRejectedBeforeItCanReplaceTheReadyPayload() throws {
        var coordinator = EditorHandoffCoordinator()
        let first = try handoff()
        _ = coordinator.transition(first)

        let second = try AnnotationHandoff(
            sessionID: UUID(uuidString: "33333333-3333-3333-3333-333333333333")!,
            source: .quickActions, destination: .editor, imageSize: imageSize,
            selection: selection, history: history, draft: nil, style: style, focus: .canvas
        )
        XCTAssertEqual(coordinator.transition(second), .failed(.transitionAlreadyFinished))
        XCTAssertEqual(coordinator.phase, .ready(sessionID: sessionID))
        XCTAssertEqual(coordinator.acceptedHandoff, first)
    }

    func testCoordinatorRetainsTheFirstPayloadWhenTheReadyOutcomeIsDiscarded() throws {
        var coordinator = EditorHandoffCoordinator()
        let first = try handoff()
        _ = coordinator.transition(first)

        XCTAssertEqual(coordinator.acceptedHandoff?.selection, first.selection)
        XCTAssertEqual(coordinator.acceptedHandoff?.history, first.history)
        XCTAssertEqual(coordinator.acceptedHandoff?.style, first.style)
        XCTAssertEqual(coordinator.acceptedHandoff?.draft, first.draft)
        XCTAssertEqual(coordinator.acceptedHandoff?.focus, first.focus)

        let later = try AnnotationHandoff(
            sessionID: UUID(uuidString: "33333333-3333-3333-3333-333333333333")!,
            source: .quickActions, destination: .editor, imageSize: imageSize,
            selection: try .init(x: 20, y: 30, width: 200, height: 100),
            history: history, draft: nil, style: style, focus: .canvas
        )
        XCTAssertEqual(coordinator.transition(later), .failed(.transitionAlreadyFinished))
        XCTAssertEqual(coordinator.acceptedHandoff, first)
    }

    func testTheSameSessionCannotBeAcceptedAfterASessionRecordIsSeeded() throws {
        var coordinator = EditorHandoffCoordinator()
        _ = coordinator.transition(try handoff())
        XCTAssertEqual(coordinator.transition(try handoff()), .failed(.duplicateSession))
        XCTAssertEqual(coordinator.phase, .ready(sessionID: sessionID))
    }

    func testUnsupportedRouteIsFailedAndBecomesTerminal() throws {
        var coordinator = EditorHandoffCoordinator()
        let reverse = try handoff(source: .editor, destination: .quickActions)

        XCTAssertEqual(coordinator.transition(reverse), .failed(.unsupportedSource))
        XCTAssertEqual(coordinator.phase, .failed(.unsupportedSource))
        XCTAssertEqual(coordinator.transition(try handoff()), .failed(.transitionAlreadyFinished))
    }

    func testAnnotationHandoffValidationRejectsUnfocusedOrVisibleSurfacesBeforeCoordinator() throws {
        XCTAssertThrowsError(try AnnotationHandoff(
            sessionID: sessionID, source: .quickActions, destination: .editor,
            imageSize: imageSize, selection: selection, history: history, draft: nil,
            style: style, focus: .canvas, sourceDismissed: false
        )) { XCTAssertEqual($0 as? AnnotationHandoff.ValidationError, .sourceNotDismissed) }
        XCTAssertThrowsError(try AnnotationHandoff(
            sessionID: sessionID, source: .quickActions, destination: .editor,
            imageSize: imageSize, selection: selection, history: history, draft: nil,
            style: style, focus: .canvas, destinationFocused: false
        )) { XCTAssertEqual($0 as? AnnotationHandoff.ValidationError, .destinationNotFocused) }
    }

    func testDraftAndFocusMustBeConsistentBeforeTransition() throws {
        let textDraft = try AnnotationHandoff.Draft(
            annotationID: nil, text: "draft", cursorOffset: 5, style: textStyle
        )
        XCTAssertThrowsError(try AnnotationHandoff(
            sessionID: sessionID, source: .quickActions, destination: .editor,
            imageSize: imageSize, selection: selection, history: history,
            draft: textDraft, style: textStyle, focus: .canvas
        )) { XCTAssertEqual($0 as? AnnotationHandoff.ValidationError, .invalidDraftSelection) }
    }

    func testPinMustMatchTheOneShotEditorRouteAndCanvasFocus() throws {
        let pin = try handoff(source: .pin)
        var fromPin = EditorHandoffCoordinator(expectedSource: .pin)
        XCTAssertEqual(fromPin.transition(pin), .ready(pin))
        XCTAssertEqual(fromPin.transition(pin), .failed(.duplicateSession))
        var normal = EditorHandoffCoordinator()
        XCTAssertEqual(normal.transition(pin), .failed(.unsupportedSource))
        var mismatch = EditorHandoffCoordinator(expectedSource: .pin)
        XCTAssertEqual(mismatch.transition(try handoff()), .failed(.unsupportedSource))
        var other = EditorHandoffCoordinator(expectedSource: .pin)
        XCTAssertEqual(other.transition(try handoff(source: .pin, destination: .quickActions)),
                       .failed(.unsupportedDestination))
        var unsupported = EditorHandoffCoordinator(expectedSource: .editor)
        XCTAssertEqual(unsupported.transition(try handoff(source: .editor, destination: .pin)),
                       .failed(.unsupportedSource))
        let draft = try AnnotationHandoff.Draft(annotationID: nil, text: "pending", cursorOffset: 7, style: textStyle)
        var composing = EditorHandoffCoordinator(expectedSource: .pin)
        XCTAssertEqual(composing.transition(try handoff(draft: draft, source: .pin)), .failed(.draftFocusMismatch))
    }
}
