import Foundation
import XCTest
@testable import FinepinCore

final class AnnotationHandoffTests: XCTestCase {
    func testQuickActionsHandoffRoundTripsDraftHistoryAndFocus() throws {
        let style = try AnnotationHandoff.Style(tool: .text, colorHex: "#12abef", fontSize: 36)
        let draft = try AnnotationHandoff.Draft(
            annotationID: UUID(),
            text: "AB\nCD",
            cursorOffset: 3,
            selectionStart: 1,
            selectionLength: 1,
            style: style
        )
        let history = try AnnotationHandoff.History(
            revision: 4,
            undoCount: 3,
            redoCount: 1,
            encodedAnnotations: Data([0x01, 0x02, 0x03])
        )
        let handoff = try AnnotationHandoff(
            sessionID: UUID(),
            source: .quickActions,
            destination: .editor,
            imageSize: try .init(width: 1920, height: 1080),
            selection: try .init(x: 120, y: 64, width: 800, height: 600),
            history: history,
            draft: draft,
            style: style,
            focus: .annotationInput
        )

        let encoded = try JSONEncoder().encode(handoff)
        let decoded = try JSONDecoder().decode(AnnotationHandoff.self, from: encoded)
        XCTAssertEqual(decoded, handoff)
        XCTAssertEqual(decoded.history.encodedAnnotations, Data([0x01, 0x02, 0x03]))
        XCTAssertEqual(decoded.draft?.cursorOffset, 3)
        XCTAssertEqual(decoded.focus, .annotationInput)
        XCTAssertTrue(decoded.sourceDismissed)
        XCTAssertTrue(decoded.destinationFocused)
    }

    func testSelectionMustBeNonEmptyAndInsideTheFrozenImage() throws {
        let imageSize = try AnnotationHandoff.PixelSize(width: 100, height: 80)
        XCTAssertThrowsError(try AnnotationHandoff.PixelRect(x: 0, y: 0, width: 0, height: 20))

        let style = try AnnotationHandoff.Style(tool: .arrow, colorHex: "#FFFFFF", fontSize: 24)
        let history = try AnnotationHandoff.History(revision: 0, undoCount: 0, redoCount: 0, encodedAnnotations: Data())
        let outside = try AnnotationHandoff.PixelRect(x: 90, y: 20, width: 20, height: 20)
        XCTAssertThrowsError(try AnnotationHandoff(
            sessionID: UUID(), source: .quickActions, destination: .editor,
            imageSize: imageSize, selection: outside, history: history, draft: nil,
            style: style, focus: .canvas
        )) { error in
            XCTAssertEqual(error as? AnnotationHandoff.ValidationError, .selectionOutsideImage)
        }
    }

    func testDraftFocusMatchesWhetherAnInputIsActive() throws {
        let style = try AnnotationHandoff.Style(tool: .text, colorHex: "#abcdef", fontSize: 24)
        let history = try AnnotationHandoff.History(revision: 1, undoCount: 1, redoCount: 0, encodedAnnotations: Data([1]))
        let draft = try AnnotationHandoff.Draft(annotationID: nil, text: "draft", cursorOffset: 5, style: style)
        XCTAssertThrowsError(try AnnotationHandoff(
            sessionID: UUID(), source: .quickActions, destination: .editor,
            imageSize: try .init(width: 640, height: 480),
            selection: try .init(x: 0, y: 0, width: 640, height: 480),
            history: history, draft: draft, style: style, focus: .canvas
        )) { error in
            XCTAssertEqual(error as? AnnotationHandoff.ValidationError, .invalidDraftSelection)
        }
    }

    func testHandoffCannotLeaveTheSourceVisibleOrUnfocused() throws {
        let style = try AnnotationHandoff.Style(tool: .arrow, colorHex: "#000000", fontSize: 24)
        let history = try AnnotationHandoff.History(revision: 0, undoCount: 0, redoCount: 0, encodedAnnotations: Data())
        XCTAssertThrowsError(try AnnotationHandoff(
            sessionID: UUID(), source: .quickActions, destination: .editor,
            imageSize: try .init(width: 640, height: 480),
            selection: try .init(x: 0, y: 0, width: 640, height: 480),
            history: history, draft: nil, style: style, focus: .canvas,
            sourceDismissed: false
        )) { error in
            XCTAssertEqual(error as? AnnotationHandoff.ValidationError, .sourceNotDismissed)
        }
    }

    func testDecodingRejectsAStaleSchemaOrVisibleSource() throws {
        let style = try AnnotationHandoff.Style(tool: .arrow, colorHex: "#000000", fontSize: 24)
        let history = try AnnotationHandoff.History(revision: 0, undoCount: 0, redoCount: 0, encodedAnnotations: Data())
        let handoff = try AnnotationHandoff(
            sessionID: UUID(), source: .quickActions, destination: .editor,
            imageSize: try .init(width: 640, height: 480),
            selection: try .init(x: 0, y: 0, width: 640, height: 480),
            history: history, draft: nil, style: style, focus: .canvas
        )
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(handoff)) as? [String: Any])
        object["schemaVersion"] = 99
        XCTAssertThrowsError(try JSONDecoder().decode(AnnotationHandoff.self, from: JSONSerialization.data(withJSONObject: object))) { error in
            XCTAssertEqual(error as? AnnotationHandoff.ValidationError, .unsupportedSchema)
        }
        object["schemaVersion"] = AnnotationHandoff.currentSchemaVersion
        object["sourceDismissed"] = false
        XCTAssertThrowsError(try JSONDecoder().decode(AnnotationHandoff.self, from: JSONSerialization.data(withJSONObject: object))) { error in
            XCTAssertEqual(error as? AnnotationHandoff.ValidationError, .sourceNotDismissed)
        }
    }
}
