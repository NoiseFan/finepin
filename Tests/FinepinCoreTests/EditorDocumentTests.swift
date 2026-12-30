import CoreGraphics
import Foundation
import Testing
@testable import FinepinCore

struct EditorDocumentTests {
    private func source() throws -> EditorSource {
        let bitmap = try #require(CGContext(data: nil, width: 360, height: 200, bitsPerComponent: 8,
                                           bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 360, height: 200))
        return try EditorSource(sessionID: UUID(), image: #require(bitmap.makeImage()),
                                selection: CGRect(x: 45, y: 6, width: 180, height: 112))
    }

    @Test func handoffRequiresObservedFocusAndMatchingSession() throws {
        let input = try source()
        #expect(throws: AnnotationHandoff.ValidationError.sourceNotDismissed) {
            try input.handoff(sourceDismissed: false, destinationFocused: true)
        }
        #expect(throws: AnnotationHandoff.ValidationError.destinationNotFocused) {
            try input.handoff(sourceDismissed: true, destinationFocused: false)
        }
        let old = try source().handoff(sourceDismissed: true, destinationFocused: true)
        #expect(throws: AnnotationHandoff.ValidationError.invalidHistory) {
            try EditorDocument(source: input, accepted: old)
        }
        let handoff = try input.handoff(sourceDismissed: true, destinationFocused: true)
        #expect(handoff.selection.x == 45 && handoff.selection.y == 6)
        #expect(handoff.imageSize.width == 360 && handoff.imageSize.height == 200)
        #expect(input.crop.width == 180 && input.crop.height == 112)
    }

    @Test func undoAndRedoPreserveOriginalPixelsAndForkOnANewMark() throws {
        let input = try source()
        let handoff = try input.handoff(sourceDismissed: true, destinationFocused: true)
        var doc = try EditorDocument(source: input, accepted: handoff)
        #expect(!doc.canUndo && !doc.canRedo)
        doc.append(CGRect(x: 10, y: 8, width: 40, height: 20))
        doc.append(CGRect(x: 70, y: 64, width: 50, height: 20))
        try check(doc, first: true, second: true)
        doc.undo()
        try check(doc, first: true, second: false)
        doc.undo()
        #expect(doc.renderedImage() === input.crop)
        doc.redo()
        doc.redo()
        try check(doc, first: true, second: true)
        doc.undo()
        doc.append(.zero)
        #expect(doc.canRedo)
        doc.append(CGRect(x: 110, y: 10, width: 30, height: 20))
        #expect(!doc.canRedo)
        doc.redo()
        try check(doc, first: true, second: false)
    }

    @Test func existingHistoryImportsBothBranches() throws {
        let input = try source()
        let existing = [CGRect(x: 10, y: 8, width: 40, height: 20), CGRect(x: 70, y: 64, width: 50, height: 20)]
        let handoff = try AnnotationHandoff(sessionID: input.sessionID, source: .quickActions, destination: .editor,
                                            imageSize: input.imageSize, selection: input.selection,
                                            history: .init(revision: 3, undoCount: 1, redoCount: 1,
                                                           encodedAnnotations: JSONEncoder().encode(existing)),
                                            draft: nil, style: .init(tool: .rectangle, colorHex: "#FF3B30", fontSize: 16),
                                            focus: .canvas)
        var doc = try EditorDocument(source: input, accepted: handoff)
        let legacyRed: [UInt8] = [255, 59, 48, 255]
        try check(doc, first: true, second: false, ink: legacyRed)
        doc.redo()
        try check(doc, first: true, second: true, ink: legacyRed)
    }

    @Test func aspectFitMapsBottomLeftViewToTopLeftPixels() {
        let viewport = EditorViewport(pixels: CGSize(width: 800, height: 400),
                                      in: CGRect(x: 50, y: 40, width: 400, height: 280))
        #expect(viewport.frame == CGRect(x: 50, y: 80, width: 400, height: 200))
        #expect(viewport.pixel(at: CGPoint(x: 150, y: 250)) == CGPoint(x: 200, y: 60))
        #expect(viewport.pixel(at: CGPoint(x: -1, y: 50)) == CGPoint(x: 0, y: 400))
    }

    private func check(_ doc: EditorDocument, first: Bool, second: Bool, ink: [UInt8] = [255, 74, 77, 255]) throws {
        let image = try #require(doc.renderedImage())
        let provider = try #require(image.dataProvider)
        let data = try #require(provider.data) as Data
        #expect(image.width == 180 && image.height == 112)
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let offset = y * image.bytesPerRow + x * 4
            return Array(data[offset..<(offset + 4)])
        }
        let paper: [UInt8] = [255, 255, 255, 255]
        #expect(pixel(30, 8) == (first ? ink : paper))
        #expect(pixel(90, 64) == (second ? ink : paper))
        #expect(pixel(30, 18) == paper)
    }
}
