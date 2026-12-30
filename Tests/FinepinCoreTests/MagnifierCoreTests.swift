import AppKit
import XCTest
@testable import FinepinCore

final class MagnifierCoreTests: XCTestCase {
    private let canvas = CGRect(x: 0, y: 0, width: 400, height: 400)

    private func sampler(width: Int, height: Int, bytes: [UInt8]? = nil,
                         space: CFString = CGColorSpace.sRGB) throws -> MagnifierSampler {
        let data = Data(bytes ?? Array(repeating: 255, count: width * height * 4))
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let rgb = try XCTUnwrap(CGColorSpace(name: space))
        let format = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let image = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8,
                                          bitsPerPixel: 32, bytesPerRow: width * 4, space: rgb,
                                          bitmapInfo: format.union(.byteOrder32Big), provider: provider,
                                          decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        return try XCTUnwrap(MagnifierSampler(image: image))
    }

    func testZoomClampsInitializationAndStepsInBothDirections() {
        let standard = MagnifierZoom()
        XCTAssertEqual(standard.pixelsPerRow, 18)
        XCTAssertEqual(standard.cellSize, 124.0 / 18)
        XCTAssertEqual(standard.zoomIn().pixelsPerRow, 17)
        XCTAssertEqual(standard.zoomOut().pixelsPerRow, 19)
        let closest = MagnifierZoom(pixelsPerRow: .min)
        let farthest = MagnifierZoom(pixelsPerRow: .max)
        XCTAssertEqual(closest.pixelsPerRow, 11)
        XCTAssertEqual(farthest.pixelsPerRow, 26)
        XCTAssertEqual(closest.zoomIn(), closest)
        XCTAssertEqual(farthest.zoomOut(), farthest)
        XCTAssertEqual(closest.zoomOut().pixelsPerRow, 12)
        XCTAssertEqual(farthest.zoomIn().pixelsPerRow, 25)
    }

    func testEveryZoomKeepsTheSameSourcePixelAtTheCenterOfAnOddPatch() throws {
        let source = try sampler(width: 40, height: 40)
        for step in 11...26 {
            let zoom = MagnifierZoom(pixelsPerRow: step)
            let sample = try XCTUnwrap(source.sample(at: CGPoint(x: 204, y: 198), in: canvas, zoom: zoom))
            let side = step.isMultiple(of: 2) ? step + 1 : step + 2
            XCTAssertEqual(sample.patch.width, side)
            XCTAssertEqual(sample.patch.height, side)
            XCTAssertEqual(sample.centerCell, CGPoint(x: side / 2, y: side / 2))
            XCTAssertEqual(sample.position.x, 20.4, accuracy: 0.0001)
            XCTAssertEqual(sample.position.y, 20.2, accuracy: 0.0001)
            XCTAssertEqual(sample.colorHex, "#FFFFFF")
        }
    }

    func testClippedNeighborhoodKeepsTheSourceCellAtOppositeCorners() throws {
        let source = try sampler(width: 40, height: 40)
        let first = try XCTUnwrap(source.sample(at: CGPoint(x: 0, y: 400), in: canvas))
        let last = try XCTUnwrap(source.sample(at: CGPoint(x: 399, y: 1), in: canvas))
        XCTAssertEqual(first.patch.width, 10)
        XCTAssertEqual(first.patch.height, 10)
        XCTAssertEqual(first.centerCell, .zero)
        XCTAssertEqual(last.patch.width, 10)
        XCTAssertEqual(last.patch.height, 10)
        XCTAssertEqual(last.centerCell, CGPoint(x: 9, y: 9))
    }

    func testPatchKeepsTheSampledCellCenteredAtEveryZoomAndClippedEdge() throws {
        let source = try sampler(width: 37, height: 15)
        let lens = CGRect(x: -31.5, y: 6.25, width: 128, height: 128)
        for step in 11...26 {
            let zoom = MagnifierZoom(pixelsPerRow: step)
            for x in [0.0, 150.5, 399.9] {
                for y in [0.1, 201.8, 400.0] {
                    let sample = try XCTUnwrap(source.sample(at: CGPoint(x: x, y: y), in: canvas, zoom: zoom))
                    let patch = sample.patchFrame(in: lens, zoom: zoom)
                    let dx = patch.width / CGFloat(sample.patch.width)
                    let dy = patch.height / CGFloat(sample.patch.height)
                    XCTAssertEqual(dx, dy, accuracy: 1e-10)
                    XCTAssertEqual(patch.minX + dx * (sample.centerCell.x + 0.5), lens.midX, accuracy: 1e-10)
                    XCTAssertEqual(patch.maxY - dy * (sample.centerCell.y + 0.5), lens.midY, accuracy: 1e-10)
                }
            }
        }
    }

    func testFractionalMappingUsesTheFrozenTopRowAndNonzeroCanvasOrigin() throws {
        let source = try sampler(width: 2, height: 2, bytes: [
            0x21, 0x28, 0x30, 255, 0xAB, 0xCD, 0xEF, 255,
            0x01, 0x02, 0x03, 255, 0xFE, 0xDC, 0xBA, 255
        ])
        let area = CGRect(x: -100, y: 40, width: 8, height: 4)
        let top = try XCTUnwrap(source.sample(at: CGPoint(x: -100, y: 44), in: area))
        XCTAssertEqual(top.position, .zero)
        XCTAssertEqual(top.colorHex, "#212830")
        let sample = try XCTUnwrap(source.sample(at: CGPoint(x: -95, y: 43), in: area))
        XCTAssertEqual(sample.position, CGPoint(x: 1.25, y: 0.5))
        XCTAssertEqual(sample.colorHex, "#ABCDEF")
        XCTAssertEqual(source.sample(at: CGPoint(x: -99, y: 41), in: area)?.colorHex, "#010203")
        XCTAssertEqual(source.sample(at: CGPoint(x: -93, y: 41), in: area)?.colorHex, "#FEDCBA")
    }

    func testIntegerPixelBoundaryDoesNotFallIntoThePreviousCell() throws {
        let area = CGRect(x: 0, y: 0, width: 1440, height: 1)
        for scale in [1, 2] {
            var row = Array(repeating: UInt8(255), count: 1440 * scale * 4)
            row[13 * scale * 4] = 0
            let source = try sampler(width: 1440 * scale, height: 1, bytes: row)
            XCTAssertEqual(source.sample(at: CGPoint(x: 13, y: 1), in: area)?.colorHex, "#00FFFF")
            XCTAssertEqual(source.sample(at: CGPoint(x: CGFloat(13).nextDown, y: 1), in: area)?.colorHex, "#FFFFFF")
        }
    }

    func testInvalidCanvasAndOutsidePointsHaveNoSampleOrPlacement() throws {
        let source = try sampler(width: 1, height: 1)
        for point in [CGPoint(x: -1, y: 20), CGPoint(x: 400, y: 20), CGPoint(x: 10, y: 0),
                      CGPoint(x: 10, y: 401), CGPoint(x: CGFloat.nan, y: 10), CGPoint(x: 10, y: CGFloat.infinity)] {
            XCTAssertNil(source.sample(at: point, in: canvas))
            XCTAssertNil(MagnifierPlacement(pointer: point, canvas: canvas))
        }
        let point = CGPoint(x: 1, y: 1)
        for area in [CGRect.zero, .null, .infinite, CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 5)] {
            XCTAssertNil(source.sample(at: point, in: area))
            XCTAssertNil(MagnifierPlacement(pointer: point, canvas: area))
        }
    }

    func testTransparentPixelsDoNotReuseThePreviousColorAndPartialAlphaIsRemoved() throws {
        let source = try sampler(width: 2, height: 1, bytes: [128, 64, 0, 128, 0, 0, 0, 0])
        let first = CGPoint(x: 10, y: 200)
        XCTAssertEqual(source.sample(at: first, in: canvas)?.colorHex, "#FF8000")
        let empty = try XCTUnwrap(source.sample(at: CGPoint(x: 220, y: 200), in: canvas))
        XCTAssertNil(empty.colorHex)
        XCTAssertEqual(source.sample(at: first, in: canvas)?.colorHex, "#FF8000")
    }

    func testLinearRGBIsConvertedToSRGBBeforeFormatting() throws {
        let source = try sampler(width: 1, height: 1, bytes: [128, 128, 128, 255], space: CGColorSpace.linearSRGB)
        XCTAssertEqual(source.sample(at: CGPoint(x: 20, y: 20), in: canvas)?.colorHex, "#BCBCBC")
    }

    @MainActor
    func testInvalidColorsLeaveTheIsolatedPasteboardUntouched() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.setString("existing text", forType: .string))
        let count = board.changeCount
        let invalid: [String?] = [nil, "", "ABCDEF", "#12345", "#ABCDEF\n", "#abc123", "#AB C12", "#12345678"]
        for value in invalid {
            XCTAssertFalse(MagnifierSampler.copyColor(value, to: board))
            XCTAssertEqual(board.changeCount, count)
            XCTAssertEqual(board.string(forType: .string), "existing text")
        }
        XCTAssertTrue(MagnifierSampler.copyColor("#0A1B2C", to: board))
        XCTAssertEqual(board.string(forType: .string), "#0A1B2C")
    }

    func testCornerPlacementUsesTheOppositeQuadrantAndTenPointGap() throws {
        for x in [1.0, 399.0] {
            for y in [1.0, 399.0] {
                let placement = try XCTUnwrap(MagnifierPlacement(pointer: CGPoint(x: x, y: y), canvas: canvas))
                let expected = CGRect(x: x < 200 ? 11 : 261, y: y < 200 ? 11 : 261, width: 128, height: 128)
                XCTAssertEqual(placement.frame, expected)
                XCTAssertEqual(placement.drawingOrigin, .zero)
            }
        }
    }

    func testPlacementUsesSafetyInsetAndAvoidsSelectionBeforeCropping() throws {
        let point = CGPoint(x: 200, y: 200)
        let first = try XCTUnwrap(MagnifierPlacement(pointer: point, canvas: canvas))
        XCTAssertEqual(first.frame, CGRect(x: 62, y: 210, width: 128, height: 128))
        let second = try XCTUnwrap(MagnifierPlacement(pointer: point, canvas: canvas, selection: first.frame))
        XCTAssertEqual(second.frame, CGRect(x: 210, y: 210, width: 128, height: 128))
        let edge = try XCTUnwrap(MagnifierPlacement(pointer: CGPoint(x: 138, y: 200), canvas: canvas))
        XCTAssertEqual(edge.frame.minX, 148)
    }

    func testClearClippedCandidateBeatsAnObstructedFullCandidate() throws {
        let selection = CGRect(x: 100, y: 0, width: 200, height: 400)
        let placement = try XCTUnwrap(MagnifierPlacement(pointer: CGPoint(x: 90, y: 200),
                                                         canvas: canvas, selection: selection))
        XCTAssertEqual(placement.frame, CGRect(x: 0, y: 210, width: 80, height: 128))
        XCTAssertEqual(placement.drawingOrigin, CGPoint(x: -48, y: 0))
        XCTAssertFalse(placement.frame.intersects(selection))
    }

    func testWhenEveryFullCandidateOverlapsChooseTheLeastCoveredOne() throws {
        let selection = CGRect(x: 180, y: 180, width: 90, height: 120)
        let placement = try XCTUnwrap(MagnifierPlacement(pointer: CGPoint(x: 200, y: 200),
                                                         canvas: canvas, selection: selection))
        XCTAssertEqual(placement.frame, CGRect(x: 62, y: 62, width: 128, height: 128))
    }

    func testClippedFrameRanksVisibleAreaAndPreservesTheDrawingOrigin() throws {
        let area = CGRect(x: -100, y: 50, width: 180, height: 160)
        let point = CGPoint(x: 0, y: 120)
        let first = try XCTUnwrap(MagnifierPlacement(pointer: point, canvas: area))
        XCTAssertEqual(first.frame, CGRect(x: -100, y: 130, width: 90, height: 80))
        XCTAssertEqual(first.drawingOrigin, CGPoint(x: -38, y: 0))
        XCTAssertEqual(first.lens, CGRect(x: -138, y: 130, width: 128, height: 128))
        let next = try XCTUnwrap(MagnifierPlacement(pointer: point, canvas: area, selection: first.frame))
        XCTAssertEqual(next.frame, CGRect(x: 10, y: 130, width: 70, height: 80))
        XCTAssertTrue(area.contains(next.frame))
        let blocked = try XCTUnwrap(MagnifierPlacement(pointer: point, canvas: area, selection: area))
        XCTAssertEqual(blocked.frame, first.frame)
    }
}
