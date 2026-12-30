import CoreGraphics
import Foundation
import Testing
@testable import FinepinCore

struct StepRenderingTests {
    private typealias Raster = MosaicReference
    private let center = CGPoint(x: 50, y: 50)

    @Test func capsuleContourAndTangency() {
        for number in 1...99 {
            let step = StepAnnotation(number: number, center: center, scale: 2)
            #expect(step.bounds == CGRect(x: 27, y: 27, width: 46, height: 46))
            #expect(!step.hits(step.bounds.origin))
            #expect(step.hits(CGPoint(x: 73, y: 50)))
            #expect(!step.hits(CGPoint(x: 73.01, y: 50)))
            #expect(!step.visible(in: CGRect(x: 0, y: 0, width: 33, height: 33)))
            #expect(!step.visible(in: CGRect(x: 0, y: 0, width: 27, height: 100)))
            #expect(step.visible(in: CGRect(x: 0, y: 0, width: 27.1, height: 100)))
        }
        for number in [100, 111, 999, 1234, Int.max] {
            let step = StepAnnotation(number: number, center: center, scale: 2)
            #expect(step.bounds.width > 46 && step.bounds.height == 46)
            #expect(step.hits(CGPoint(x: step.bounds.maxX - 1, y: 50)))
            #expect(!step.hits(step.bounds.origin))
            #expect(step.visible(in: CGRect(x: 0, y: 49, width: 27, height: 2)))
        }
    }

    @Test func paletteForegroundAndInkCenter() throws {
        for (index, color) in ShapeStyle.palette.enumerated() {
            let number = [1, 9, 10, 11, 99, 100, 111, 1234][index]
            let context = Raster.bitmap(100, 100)
            context.translateBy(x: 0, y: 100)
            context.scaleBy(x: 1, y: -1)
            StepBadge.draw(number, style: ShapeStyle(rgb: color), at: center, scale: 2, in: context)
            let pixels = Raster.pixels(try #require(context.makeImage()))
            let fill = UInt32(color >> 16 | (color & 0xFF00) | (color & 255) << 16) | 0xFF000000
            #expect(pixels[31 * 100 + 50] == fill)
            let foreground: UInt32 = color == 0xFFFFFF ? 0xFF000000 : 0xFFFFFFFF
            let ink = pixels.indices.filter { pixels[$0] == foreground }
            try #require(ink.count > 5)
            for axis in [ink.map { $0 % 100 }, ink.map { $0 / 100 }] {
                let lo = try #require(axis.min())
                let hi = try #require(axis.max())
                #expect(abs(lo + hi - 99) <= 3, "Off-center number \(number), range \(lo)...\(hi)")
            }
        }
    }

    private func entry(_ number: Int, _ body: String, _ index: Int = 0) -> StepLegend.Entry {
        let step = StepAnnotation(number: number, center: CGPoint(x: -100, y: -100), scale: 1)
        return (step.withComment(body), ShapeStyle(rgb: ShapeStyle.palette[index]))
    }

    @Test func sortedNonemptyNotesIncludeHiddenAndPreserveAllOriginalPixels() throws {
        let source = Raster.pattern(80, 34, transparent: true)
        let original = Raster.pixels(source)
        let empty = [entry(7, " \t\n"), entry(12, "")]
        #expect(StepLegend.appending(to: source, entries: empty, scale: 2) === source)
        let entries = [entry(3, "Last\r\n\nline", 4), entry(1, "First")] + empty
        for scale in [1, 2] {
            let output = try #require(StepLegend.appending(to: source, entries: entries, scale: CGFloat(scale)))
            let w = output.width
            try #require(w == 80 + 288 * scale && output.height == (42 + 4 * 23 + 16) * scale)
            let pixels = Raster.pixels(output)
            let changes = original.indices.filter { pixels[($0 / 80) * w + $0 % 80] != original[$0] }
            #expect(changes.isEmpty)
            #expect((34..<output.height).allSatisfy { row in
                pixels[row * w ..< row * w + 80].allSatisfy { $0 == .max }
            })
            #expect(pixels[32 * scale * w + 80 + 26 * scale] == 0xFF4D4AFF)
            #expect(pixels[71 * scale * w + 80 + 26 * scale] == 0xFFF78E00)
            for y in [21, 60, 83, 106] {
                let hasInk = (y * scale..<(y + 23) * scale).contains { row in
                    let start = row * w + 80 + 57 * scale
                    return pixels[start..<start + 205 * scale].contains { $0 != .max }
                }
                #expect(hasInk == (y != 83))
            }
        }
    }

    @Test func wrappingLongLinesHoldsMarginsAndTallImagesKeepHeight() throws {
        let small = Raster.pattern(40, 10)
        let long = String(repeating: "W", count: 120)
        let output = try #require(StepLegend.appending(to: small, entries: [entry(100, long)], scale: 1))
        #expect(output.width == 328)
        #expect(output.height >= 42 + 8 * 23)
        let pixels = Raster.pixels(output)
        let margin = (0..<output.height).allSatisfy { row in
            let end = (row + 1) * output.width
            return pixels[end - 20..<end].allSatisfy { $0 == .max }
        }
        #expect(margin)
        let tall = Raster.pattern(20, 300)
        let fitted = try #require(StepLegend.appending(to: tall, entries: [entry(1, "A")], scale: 1.5))
        #expect(fitted.width == 452 && fitted.height == 300)
        for invalid in [CGFloat.infinity, -.infinity, .nan, 0, -1, .greatestFiniteMagnitude] {
            #expect(StepLegend.appending(to: small, entries: [entry(1, "A")], scale: invalid) == nil)
        }
    }
}
