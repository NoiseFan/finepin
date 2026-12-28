import Foundation
import XCTest
@testable import FinepinCore

final class AnnotationHandoffTests: XCTestCase {
    func testQuickActionsHandoffRoundTripsDraftHistoryAndFocus() throws {
        let style = try AnnotationHandoff.Style(tool: .text, colorHex: "#12abef", fontSize: 36)
        let draft = try AnnotationHandoff.Draft(
            annotationID: UUID(),
            text: "A\u{1F600}\nCD",
            cursorOffset: 3,
            selectionStart: 1,
            selectionLength: 2,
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
            style: try .init(tool: .arrow, colorHex: "#FEDCBA", fontSize: 24),
            focus: .annotationInput
        )

        let encoded = try JSONEncoder().encode(handoff)
        let decoded = try JSONDecoder().decode(AnnotationHandoff.self, from: encoded)
        XCTAssertEqual(decoded, handoff)
        XCTAssertEqual(decoded.history.encodedAnnotations, Data([0x01, 0x02, 0x03]))
        XCTAssertEqual(decoded.draft?.cursorOffset, 3)
        XCTAssertEqual(decoded.draft?.style.colorHex, "#12ABEF")
        XCTAssertEqual(decoded.style.tool, .arrow)
        XCTAssertNotEqual(decoded.draft?.style, decoded.style)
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

    func testHandoffCannotLeaveTheSourceVisible() throws {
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

    func testImageAndCropRejectInvalidDimensionsAndNonFiniteCoordinates() throws {
        XCTAssertThrowsError(try AnnotationHandoff.PixelSize(width: 0, height: 80))
        XCTAssertThrowsError(try AnnotationHandoff.PixelSize(width: 100, height: -1))
        for value in [-1, Double.nan, .infinity, -.infinity] {
            XCTAssertThrowsError(try AnnotationHandoff.PixelRect(x: value, y: 0, width: 1, height: 1))
            XCTAssertThrowsError(try AnnotationHandoff.PixelRect(x: 0, y: value, width: 1, height: 1))
            XCTAssertThrowsError(try AnnotationHandoff.PixelRect(x: 0, y: 0, width: value, height: 1))
            XCTAssertThrowsError(try AnnotationHandoff.PixelRect(x: 0, y: 0, width: 1, height: value))
        }
    }

    func testStyleRequiresExactRGBAndFiniteFontWithinInclusiveLimits() throws {
        for color in ["#FF00AA\n", "#FF00AA ", "FF00AA", "#123", "#11223344", "#ABCDEX"] {
            XCTAssertThrowsError(try AnnotationHandoff.Style(tool: .text, colorHex: color, fontSize: 12))
        }
        for fontSize in [7.99, 144.01, Double.nan, .infinity, -.infinity] {
            XCTAssertThrowsError(try AnnotationHandoff.Style(tool: .text, colorHex: "#112233", fontSize: fontSize))
        }
        for fontSize in [8.0, 144.0] {
            let style = try AnnotationHandoff.Style(tool: .text, colorHex: "#12abEf", fontSize: fontSize)
            XCTAssertEqual(style.colorHex, "#12ABEF")
        }
    }

    func testDraftRequiresTextToolAndValidUTF16Boundaries() throws {
        let style = try AnnotationHandoff.Style(tool: .text, colorHex: "#abcdef", fontSize: 24)
        let text = "A\u{1F600}B"
        func draft(_ cursor: Int, start: Int? = nil, length: Int = 0) throws -> AnnotationHandoff.Draft {
            try .init(annotationID: nil, text: text, cursorOffset: cursor,
                      selectionStart: start, selectionLength: length, style: style)
        }
        XCTAssertNoThrow(try draft(4, start: 1, length: 2))
        XCTAssertNoThrow(try draft(0, start: 4, length: 0))
        for offset in [-1, 2, 5] {
            XCTAssertThrowsError(try draft(offset))
            XCTAssertThrowsError(try draft(0, start: offset))
        }
        XCTAssertThrowsError(try draft(0, start: 1, length: 1))
        XCTAssertThrowsError(try draft(0, start: 3, length: 2))
        XCTAssertThrowsError(try draft(0, start: 1, length: .max))
        XCTAssertThrowsError(try draft(0, start: .max, length: 1))
        XCTAssertThrowsError(try draft(0, start: 0, length: -1))
        XCTAssertThrowsError(try draft(0, length: 1))
        let arrow = try AnnotationHandoff.Style(tool: .arrow, colorHex: "#ffffff", fontSize: 24)
        XCTAssertThrowsError(try AnnotationHandoff.Draft(annotationID: nil, text: text, cursorOffset: 0, style: arrow))
    }

    private func canvasHandoff() throws -> AnnotationHandoff {
        let style = try AnnotationHandoff.Style(tool: .arrow, colorHex: "#000000", fontSize: 24)
        let history = try AnnotationHandoff.History(revision: 0, undoCount: 0, redoCount: 0, encodedAnnotations: Data())
        return try AnnotationHandoff(
            sessionID: UUID(), source: .quickActions, destination: .editor,
            imageSize: try .init(width: 640, height: 480),
            selection: try .init(x: 0, y: 0, width: 640, height: 480),
            history: history, draft: nil, style: style, focus: .canvas
        )
    }

    func testCanvasRoundTripKeepsEmptyHistoryWithoutADraft() throws {
        let handoff = try canvasHandoff()
        let data = try JSONEncoder().encode(handoff)
        let decoded = try JSONDecoder().decode(AnnotationHandoff.self, from: data)
        XCTAssertEqual(decoded, handoff)
        XCTAssertEqual(decoded.schemaVersion, AnnotationHandoff.currentSchemaVersion)
        XCTAssertNil(decoded.draft)
    }

    func testDecodingRejectsInconsistentSchemaSurfacesAndFocus() throws {
        let data = try JSONEncoder().encode(canvasHandoff())
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cases: [(String, Any, AnnotationHandoff.ValidationError)] = [
            ("schemaVersion", 99, .unsupportedSchema),
            ("destination", "quickActions", .identicalSurfaces),
            ("source", "editor", .identicalSurfaces),
            ("sourceDismissed", false, .sourceNotDismissed),
            ("destinationFocused", false, .destinationNotFocused),
            ("focus", "annotationInput", .invalidDraftSelection)
        ]
        for (key, value, expected) in cases {
            var object = original
            object[key] = value
            let invalid = try JSONSerialization.data(withJSONObject: object)
            XCTAssertThrowsError(try JSONDecoder().decode(AnnotationHandoff.self, from: invalid)) { error in
                XCTAssertEqual(error as? AnnotationHandoff.ValidationError, expected, key)
            }
        }
    }

    func testDecodingRevalidatesNestedGeometryHistoryAndStyle() throws {
        let data = try JSONEncoder().encode(canvasHandoff())
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cases: [(String, String, Any)] = [
            ("imageSize", "height", 0),
            ("selection", "width", 0),
            ("selection", "x", 1),
            ("selection", "height", 481),
            ("history", "undoCount", -1),
            ("history", "redoCount", -1),
            ("history", "revision", -1),
            ("history", "encodedAnnotations", "!"),
            ("style", "tool", "unknown"),
            ("style", "colorHex", "#12345"),
            ("style", "fontSize", 145)
        ]
        for (section, key, value) in cases {
            var object = original
            var nested = try XCTUnwrap(original[section] as? [String: Any])
            nested[key] = value
            object[section] = nested
            let invalid = try JSONSerialization.data(withJSONObject: object)
            XCTAssertThrowsError(try JSONDecoder().decode(AnnotationHandoff.self, from: invalid), "\(section).\(key)")
        }
    }

    func testDecodingRejectsOverflowingDraftRangeWithoutTrapping() throws {
        let style = try AnnotationHandoff.Style(tool: .text, colorHex: "#123ABC", fontSize: 14)
        let draft = try AnnotationHandoff.Draft(annotationID: nil, text: "AB", cursorOffset: 2,
                                                selectionStart: 1, selectionLength: 1, style: style)
        let data = try JSONEncoder().encode(draft)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["selectionLength"] = Int.max
        let invalid = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try JSONDecoder().decode(AnnotationHandoff.Draft.self, from: invalid)) { error in
            XCTAssertEqual(error as? AnnotationHandoff.ValidationError, .invalidDraftSelection)
        }
    }
}
