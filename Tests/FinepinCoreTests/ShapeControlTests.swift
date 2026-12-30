import CoreGraphics
import Foundation
import Testing
@testable import FinepinCore

struct ShapeControlTests {
    // Simulate a saved stroke whose RGB predates the current presets.
    private let ink = ShapeStyle(rgb: 0xFF3B30, width: 4)
    private let blue = ShapeStyle(rgb: ShapeStyle.palette[4], width: 7)
    private let rect = CGRect(x: 40, y: 40, width: 160, height: 80)

    // Inspect the top-left raster at 2x backing resolution. The viewport
    // scale (points per image pixel) varies independently of that density.
    private func render(_ document: EditorDocument, at scale: CGFloat) throws -> CGContext {
        let factor = scale * 2
        let target = MosaicReference.bitmap(Int(document.size.width * factor), Int(document.size.height * factor))
        target.scaleBy(x: factor, y: factor)
        #expect(document.draw(in: target, selectionScale: scale))
        return target
    }

    private func rgb(_ target: CGContext, _ x: Int, _ y: Int) -> Int {
        let pixel = target.data!.advanced(by: target.bytesPerRow * y + x * 4).assumingMemoryBound(to: UInt8.self)
        return Int(pixel[0]) << 16 | Int(pixel[1]) << 8 | Int(pixel[2])
    }

    @Test(arguments: [CGFloat(0.5), 1, 1.5, 2])
    func ellipseHandlesAndDashedBoxFollowPaletteWithoutChangingTheInk(scale: CGFloat) throws {
        var doc = EditorDocument(crop: MosaicReference.pattern(240, 160))
        doc.markup.tool = .ellipse
        for width in [1, 20] {
            let mark = ShapeMark(ellipse: rect, style: ShapeStyle(rgb: ink.rgb, width: width))
            doc.markup.commit(mark, replacing: nil)
            let original = try #require(doc.outputPNG())
            doc.markup.style = blue
            let frame = try render(doc, at: scale)
            #expect(mark.handles.count == 8)
            for (point, handle) in mark.handles {
                let cx = Int(point.x * scale * 2), cy = Int(point.y * scale * 2)
                #expect(rgb(frame, cx, cy) == 0xFFFFFF)
                #expect(rgb(frame, cx + 9, cy) == blue.rgb)
                #expect(doc.markup.hit(at: point, scale: scale) == .resize(0, handle))
            }
            #expect(doc.markup.marks == [mark] && doc.outputPNG() == original)
            let y = Int(rect.minY * scale * 2)
            let start = Int(rect.minX * scale * 2) + 16
            let segment = (start..<(start + 10)).map { rgb(frame, $0, y) }
            #expect(segment.filter { $0 == blue.rgb }.count >= 5)
            if width == 1, scale == 1 {
                // This part of the box lies well outside the oval's stroke.
                let points = (start..<(start + 10)).map { CGPoint(x: (CGFloat($0) + 0.5) / 2, y: rect.minY) }
                let hits = points.map { doc.markup.hit(at: $0, scale: scale) == .move(0) }
                #expect(hits.contains(true) && hits.contains(false))
                for i in segment.indices where segment[i] == blue.rgb { #expect(hits[i]) }
            }
            doc.undo()
        }
    }

    @Test(arguments: [CGFloat(0.5), 1, 1.5, 2])
    func controlsKeepTheirPointSizeAndUseTheLivePalette(scale: CGFloat) throws {
        var doc = EditorDocument(crop: MosaicReference.pattern(240, 160))
        let start = rect.origin
        let end = CGPoint(x: rect.maxX, y: start.y)
        for width in [4, 40] {
            let style = ShapeStyle(rgb: ink.rgb, width: width)
            let arrow = ArrowGeometry(start: start, end: end, width: width, imageWidth: doc.size.width)
            for mark in [ShapeMark(rect: rect, style: style), ShapeMark(line: arrow.line, style: style),
                         ShapeMark(arrow: arrow, style: style)] {
                doc.markup = ShapeMarkup()
                doc.markup.commit(mark, replacing: nil)
                let current = doc.markup.style
                let before = try render(doc, at: scale)
                doc.markup.style = blue
                let after = try render(doc, at: scale)
                #expect(doc.markup.marks == [mark] && doc.markup.selected == 0)
                #expect(try doc.markup.history().undoCount == 1)
                let x = Int(start.x * scale * 2)
                let y = Int(start.y * scale * 2)
                #expect(rgb(before, x + 9, y) == current.rgb)
                for (point, _) in mark.handles {
                    let cx = Int(point.x * scale * 2)
                    let cy = Int(point.y * scale * 2)
                    for offset in [-11, -10, 9, 10] {
                        #expect(rgb(after, cx + offset, cy) == blue.rgb)
                    }
                    for offset in [-7, 0, 6] {
                        #expect(rgb(after, cx, cy + offset) == 0xFFFFFF)
                    }
                    #expect(rgb(after, cx, cy - 13) != blue.rgb)
                }

                // The shaft guide fits whole periods to its length. Only
                // rectangular guides have a fixed 3 pt / 2 pt pattern.
                #expect(rgb(after, x + 20, y - 2) == ink.rgb)
                #expect(rgb(after, x + 20, y + 1) == ink.rgb)
                guard mark.rect != nil else { continue }
                let segment = (x + 16..<x + 36).map { rgb(after, $0, y) }
                // The rounded corner shifts the phase by a fraction of a
                // pixel. Integrate red coverage across two complete periods.
                let red = segment.reduce(0) { $0 + ($1 >> 16) }
                #expect(abs(red - 8 * 255) <= 4)
                #expect(segment.filter { $0 == blue.rgb }.count >= 10)
                #expect(segment.filter { $0 == ink.rgb }.count >= 6)
                #expect(segment.prefix(10).elementsEqual(segment.suffix(10)))
            }
        }
    }

    @Test(arguments: [CGFloat(0.5), 1, 1.5, 2])
    func arrowGuideMatchesTheReferenceAtBothEndsAndMidshaft(scale: CGFloat) throws {
        let origin = CGPoint(x: 20, y: 20)
        let image = MosaicReference.pattern(360, 360)
        // The reference has 129 pt between handles and a 123 pt guide.
        // Each run starts at the indicated column of the isolated 1x guide.
        let reference = [
            (3, [128, 255, 255, 95, 0, 160, 255, 255, 95, 0, 191, 255]),
            (25, [255, 31, 0, 255, 255, 255, 0, 0]),
            (55, [159, 0, 96, 255, 255, 127, 0, 128, 255, 255, 95, 0, 160]),
            (90, [0, 0, 255, 255, 255, 0, 32, 255]),
            (108, [255, 191, 0, 96, 255, 255, 159, 0, 96, 255, 255, 127])
        ]
        for tip in [CGPoint(x: 149, y: 20), CGPoint(x: 20, y: 149), CGPoint(x: 97.4, y: 123.2)] {
            for (start, end) in [(origin, tip), (tip, origin)] {
                var doc = EditorDocument(crop: image)
                let arrow = ArrowGeometry(start: CGPoint(x: start.x / scale, y: start.y / scale),
                                          end: CGPoint(x: end.x / scale, y: end.y / scale),
                                          width: ink.width, imageWidth: doc.size.width)
                let mark = ShapeMark(arrow: arrow, style: ink)
                doc.markup.commit(mark, replacing: nil)
                doc.markup.style = blue
                let target = try render(doc, at: scale)
                let dx = (end.x - start.x) / 129
                let dy = (end.y - start.y) / 129
                func coverage(_ distance: CGFloat) -> Int {
                    let x = Int(2 * (start.x + distance * dx))
                    let y = Int(2 * (start.y + distance * dy))
                    // Red is 255 in both the saved ink and white core, and
                    // zero in the selected blue. Its loss measures coverage.
                    return 255 - (rgb(target, x, y) >> 16)
                }
                for d: CGFloat in [3.5, 7.5, 32.5, 62, 67, 96.5, 121.5, 125.5] {
                    #expect(coverage(d) > 140)
                }
                for d: CGFloat in [2, 10.5, 35, 64.5, 94, 118.5, 127] {
                    #expect(coverage(d) < 40)
                }
                if dy == 0 {
                    for (offset, run) in reference {
                        let measured = run.indices.map { column in
                            let distance = CGFloat(3 + offset + column)
                            return (coverage(distance + 0.25) + coverage(distance + 0.75)) / 2
                        }
                        // Allow one 1/8-pixel antialiasing step between rasterizers.
                        #expect(zip(measured, run).allSatisfy { abs($0 - $1) <= 32 })
                    }
                }
                #expect(doc.markup.marks == [mark])
            }
        }
    }

    @Test(arguments: [CGFloat(0.5), 1, 2])
    func shortArrowKeepsBothHandlesWhenGuideInsetsMeet(scale: CGFloat) throws {
        let start = CGPoint(x: 40, y: 40)
        for length: CGFloat in [1, 6] {
            var doc = EditorDocument(crop: MosaicReference.pattern(80, 80))
            let end = CGPoint(x: start.x - length / scale, y: start.y)
            let arrow = ArrowGeometry(start: start, end: end, width: ink.width, imageWidth: doc.size.width)
            doc.markup.commit(ShapeMark(arrow: arrow, style: ink), replacing: nil)
            doc.markup.style = blue
            let target = try render(doc, at: scale)
            let right = Int(start.x * scale * 2)
            let left = Int(end.x * scale * 2)
            let y = Int(start.y * scale * 2)
            #expect(rgb(target, left, y) == 0xFFFFFF)
            #expect(rgb(target, left - 10, y) == blue.rgb)
            #expect(rgb(target, right + 9, y) == blue.rgb)
            #expect(doc.markup.hit(at: start, scale: scale) == .resize(0, .endpoint(.start)))
            #expect(doc.markup.hit(at: end, scale: scale) == .resize(0, .endpoint(.end)))
        }
    }

    @Test(arguments: [CGFloat(0.5), 1, 2])
    func visibleRimResizesButAnInvisibleTangentDoesNot(scale: CGFloat) throws {
        var doc = EditorDocument(crop: MosaicReference.pattern(240, 160))
        doc.markup.style = blue
        let edge = CGPoint(x: 0, y: 40)
        let inside = CGPoint(x: 0.5 / scale, y: 40)
        let box = CGRect(x: -5 / scale, y: 40, width: 160, height: 80)
        doc.markup.commit(ShapeMark(rect: box, style: ink), replacing: nil)
        let target = try render(doc, at: scale)
        #expect(rgb(target, 0, Int(80 * scale)) == blue.rgb)
        var drag = try #require(ShapeGesture(at: inside, scale: scale, markup: &doc.markup,
                                             canCreate: true, imageSize: doc.size))
        #expect(drag.target == .resize(0, .rectangle(.topLeft)))
        drag.update(to: CGPoint(x: 10.5 / scale, y: 50), shift: false, markup: doc.markup)
        #expect(drag.preview?.rect?.origin == CGPoint(x: 5 / scale, y: 50))
        #expect(doc.markup.marks[0].rect == box)
        let tangent = box.offsetBy(dx: -1 / scale, dy: 0)
        doc.markup.commit(ShapeMark(rect: tangent, style: ink), replacing: 0)
        #expect(doc.markup.handle(at: edge, scale: scale, imageSize: doc.size) == nil)
        #expect(doc.markup.handle(at: tangent.origin, scale: scale, imageSize: doc.size) == nil)
    }

    @Test func overlappingTargetsChooseNearestVisibleHandleOnSelectedStroke() {
        var doc = EditorDocument(crop: MosaicReference.pattern(240, 160))
        let tiny = CGRect(x: 40, y: 40, width: 8, height: 8)
        doc.markup.commit(ShapeMark(mosaic: tiny, block: 4), replacing: nil)
        doc.markup.commit(ShapeMark(mosaic: rect, block: 16), replacing: nil)
        doc.markup.selected = 0
        for handle in RectangleHandle.allCases {
            let p = handle.point(in: tiny)
            #expect(doc.markup.hit(at: p, scale: 0.5) == .resize(0, .rectangle(handle)))
        }
        #expect(doc.markup.handle(at: CGPoint(x: rect.maxX, y: rect.maxY), scale: 1, imageSize: doc.size) == nil)
        let arrow = ArrowGeometry(start: tiny.origin, end: CGPoint(x: 44, y: 40), width: 4, imageWidth: 240)
        doc.markup.commit(ShapeMark(arrow: arrow, style: ink), replacing: nil)
        #expect(doc.markup.hit(at: CGPoint(x: 42, y: 40), scale: 1) == .resize(2, .endpoint(.start)))
        #expect(doc.markup.hit(at: CGPoint(x: 43, y: 40), scale: 1) == .resize(2, .endpoint(.end)))
        #expect(doc.markup.hit(at: CGPoint(x: 50, y: 40), scale: 1) == .resize(2, .endpoint(.end)))
        #expect(doc.markup.hit(at: CGPoint(x: 50.1, y: 40), scale: 1) == .move(1))
    }

    @Test func mosaicShowsOnlyTheSelectedStrokeAndPreservesTheCompositeInEveryGap() throws {
        var doc = EditorDocument(crop: MosaicReference.pattern(240, 160))
        let back = CGRect(x: 20, y: 24, width: 120, height: 80)
        let front = CGRect(x: 100, y: 64, width: 120, height: 80)
        doc.markup.commit(ShapeMark(mosaic: back, block: 8), replacing: nil)
        doc.markup.commit(ShapeMark(mosaic: front, block: 16), replacing: nil)
        doc.markup.style = blue
        doc.markup.selected = nil
        let plain = try render(doc, at: 1)
        doc.markup.selected = 0
        let selected = try render(doc, at: 1)
        for handle in RectangleHandle.allCases {
            let point = handle.point(in: back)
            let x = Int(point.x * 2)
            let y = Int(point.y * 2)
            #expect(rgb(selected, x, y) == 0xFFFFFF)
            #expect(rgb(selected, x + 9, y) == blue.rgb)
            let other = handle.point(in: front)
            let u = Int(other.x * 2)
            let v = Int(other.y * 2)
            #expect(rgb(selected, u, v) == rgb(plain, u, v))
        }
        // Two 5 pt periods away from the handles, at 2x backing.
        let row = 60..<80
        #expect(row.filter { rgb(selected, $0, 48) == blue.rgb }.count >= 10)
        #expect(row.filter { rgb(selected, $0, 48) == rgb(plain, $0, 48) }.count >= 6)
        #expect(row.allSatisfy { rgb(selected, $0, 49) == rgb(plain, $0, 49) })
    }
}
