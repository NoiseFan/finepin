import CoreGraphics
import Foundation
import Testing
@testable import FinepinCore

struct FreehandGeometryTests {
    private func uShape(_ kind: FreehandGeometry.Kind) -> FreehandGeometry {
        var stroke = FreehandGeometry(kind, at: CGPoint(x: 10, y: 10))
        stroke.append(CGPoint(x: 10, y: 90))
        stroke.append(CGPoint(x: 90, y: 90))
        stroke.append(CGPoint(x: 90, y: 10))
        return stroke
    }

    @Test func samplesRoundTripEvenAfterClosingThePath() throws {
        let origin = CGPoint(x: 11, y: 22)
        var stroke = FreehandGeometry(.pen, at: origin)
        stroke.append(origin)
        stroke.append(CGPoint(x: CGFloat.nan, y: 22))
        #expect(!stroke.valid)
        let middle = CGPoint(x: 11.25, y: 22)
        stroke.append(middle)
        stroke.append(middle)
        stroke.append(origin)
        #expect(stroke.valid && stroke.points == [origin, middle, origin])
        let data = try JSONEncoder().encode(stroke)
        #expect(try JSONDecoder().decode(FreehandGeometry.self, from: data) == stroke)
        for payload in ["[]", "[[1,2]]", "[[1,2],[1,2]]"] {
            let data = Data(#"{"kind":"pen","points":\#(payload)}"#.utf8)
            #expect(throws: AnnotationHandoff.ValidationError.invalidHistory) {
                try JSONDecoder().decode(FreehandGeometry.self, from: data)
            }
        }
    }

    @Test func movementPreservesAllSamplesAndStrokeBounds() throws {
        for kind in [FreehandGeometry.Kind.pen, .highlighter] {
            let stroke = uShape(kind)
            let delta = CGSize(width: -31.5, height: 11.25)
            let moved = stroke.offset(by: delta)
            #expect(moved.kind == kind)
            #expect(moved.points == stroke.points.map { CGPoint(x: $0.x - 31.5, y: $0.y + 11.25) })
            #expect(moved.bounds(width: 20) == CGRect(x: -31.5, y: 11.25, width: 100, height: 100))
            #expect(moved.offset(by: CGSize(width: 31.5, height: -11.25)) == stroke)
            let data = try JSONEncoder().encode(moved)
            #expect(try JSONDecoder().decode(FreehandGeometry.self, from: data) == moved)
        }
    }

    @Test func roundedEndsAndExactToleranceLeaveTheInteriorEmpty() {
        for kind in [FreehandGeometry.Kind.pen, .highlighter] {
            let stroke = uShape(kind)
            for width in [1, 2, 5, 8, 9, 20] where width >= kind.minimumWidth {
                for scale in [CGFloat(0.5), 1, 2] {
                    let radius = max(CGFloat(width) / 2, 4 / scale)
                    for sign in [CGFloat(-1), 1] {
                        #expect(stroke.hits(CGPoint(x: 90 + sign * radius, y: 50), radius: radius))
                        #expect(!stroke.hits(CGPoint(x: 90 + sign * (radius + 0.001), y: 50), radius: radius))
                    }
                    #expect(stroke.hits(CGPoint(x: 10, y: 10 - radius), radius: radius))
                    #expect(!stroke.hits(CGPoint(x: 10 - radius, y: 10 - radius), radius: radius))
                    #expect(!stroke.hits(CGPoint(x: 50, y: 50), radius: radius))
                }
            }
        }
    }

    @Test func cropRequiresVisiblePaintRatherThanAnOverlappingBox() {
        let stroke = uShape(.pen)
        #expect(stroke.hidden(in: CGRect(x: 20, y: 25, width: 60, height: 40), width: 4))
        #expect(stroke.hidden(in: CGRect(x: 12, y: 25, width: 60, height: 40), width: 4))
        #expect(!stroke.hidden(in: CGRect(x: 11, y: 25, width: 60, height: 40), width: 4))
        #expect(!stroke.hidden(in: CGRect(x: 8, y: 25, width: 2, height: 40), width: 4))
        #expect(!stroke.hidden(in: CGRect(x: 8, y: 25, width: 2, height: 40), width: 9999))
    }

    @Test func fractionalTranslationStillMatchesDecodedHistory() throws {
        var stroke = FreehandGeometry(.pen, at: CGPoint(x: 0.1, y: 2.4))
        stroke.append(CGPoint(x: 1.7, y: 4.8))
        let moved = stroke.offset(by: CGSize(width: -100, height: 42.3))
        let data = try JSONEncoder().encode(moved)
        #expect(try JSONDecoder().decode(FreehandGeometry.self, from: data) == moved)
    }

    @Test func highlighterPaintsOncePerMarkAndPenRestoresOpaqueCoverage() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmap = try #require(CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 400,
                                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // Match the top-left source space used by EditorDocument.
        bitmap.translateBy(x: 0, y: 100)
        bitmap.scaleBy(x: 1, y: -1)
        let bytes = try #require(bitmap.data).assumingMemoryBound(to: UInt8.self)
        func pixel(_ x: Int, _ y: Int) -> [Int] {
            (0..<4).map { Int(bytes[(100 * y + x) * 4 + $0]) }
        }

        let start = CGPoint(x: 10, y: 50)
        var yellow = FreehandGeometry(.highlighter, at: start)
        yellow.append(CGPoint(x: 90, y: 50))
        yellow.append(CGPoint(x: 90, y: 90))
        yellow.append(CGPoint(x: 50, y: 90))
        yellow.append(CGPoint(x: 50, y: 10))
        yellow.append(CGPoint(x: 50, y: 70))
        bitmap.setStrokeColor(ShapeStyle(rgb: 0xFFFF00).color)
        bitmap.setLineWidth(20)
        yellow.stroke(in: bitmap)
        let single = pixel(20, 50)
        #expect([127, 128].contains(single[3]))
        #expect(single == [single[3], single[3], 0, single[3]])
        #expect(pixel(50, 50) == single)
        #expect(pixel(50, 30) == single)
        #expect((0..<100).filter { pixel(20, $0)[3] > 0 } == Array(40..<60))

        var blue = FreehandGeometry(.highlighter, at: CGPoint(x: 20, y: 10))
        blue.append(CGPoint(x: 20, y: 90))
        bitmap.setStrokeColor(ShapeStyle(rgb: 0x0000FF).color)
        blue.stroke(in: bitmap)
        let mixed = pixel(20, 50)
        #expect(zip(mixed, [64, 64, 128, 192]).allSatisfy { abs($0 - $1) <= 1 })

        var pen = FreehandGeometry(.pen, at: CGPoint(x: 10, y: 20))
        pen.append(CGPoint(x: 90, y: 20))
        bitmap.setStrokeColor(ShapeStyle(rgb: 0xFF0000).color)
        bitmap.setLineWidth(4)
        pen.stroke(in: bitmap)
        #expect((0..<100).filter { pixel(20, $0) == [255, 0, 0, 255] } == Array(18..<22))
    }
}
