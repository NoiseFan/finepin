import CoreGraphics
import Foundation
import Testing
@testable import FinepinCore

struct SelectionSizeTests {
    private let crop = CGRect(x: 100, y: 400, width: 400, height: 300)
    private let image = CGSize(width: 1600, height: 1000)

    private let bounds = CGRect(x: 0, y: 0, width: 973, height: 611)
    private let region = CGRect(x: 100, y: 180, width: 300, height: 180)

    @Test func onlyPositiveDecimalPointsAreAccepted() {
        for text in ["", "0", "0.0", "-1", "+3", "0x10", ".1", "3.", "1..1", "3 4", "nan", "inf",
                     "2e3", "S", "200\n", String(repeating: "9", count: 60)] {
            #expect(SelectionSize.pointValue(text) == nil)
        }
        #expect(SelectionSize.pointValue("0010") == 10)
        #expect(SelectionSize.pointValue("407.5") == 407.5)
        #expect(SelectionSize.pointValue("299.805625") == 299.805625)
        #expect(SelectionSize.pointValue(SelectionSize.pointText(407.5)) == 407.5)
    }

    @Test func localizedDecimalsAndPrecisionLimits() {
        let comma = Locale(identifier: "fr_FR")
        #expect(SelectionSize.pointText(407.5, locale: comma) == "407,5")
        #expect(SelectionSize.pointValue("407,5", locale: comma) == 407.5)
        #expect(SelectionSize.pointValue("407.5", locale: comma) == 407.5)
        #expect(SelectionSize.pointValue("407,5.1", locale: comma) == nil)
        #expect(SelectionSize.changedPoints("0.50", from: 0.5, locale: comma) == nil)
        #expect(SelectionSize.changedPoints("0,50", from: 0.5, locale: comma) == nil)
        #expect(SelectionSize.pointValue("0.01") == 0.01)
        #expect(SelectionSize.pointValue("0.5" + String(repeating: "0", count: 4096)) == 0.5)
        for input in ["0.001", "0.0000000001", "0." + String(repeating: "0", count: 4096) + "1"] {
            #expect(SelectionSize.pointValue(input) == nil)
        }
    }

    @Test func tinyLockedDimensionCannotCollapseTheSelection() throws {
        let narrow = CGRect(x: 100, y: 300, width: 800, height: 0.5)
        var state = SelectionSize()
        state.toggleLock(for: narrow.size)
        #expect(state.resizing(narrow, axis: .width, value: 0.01, in: bounds) == nil)
        #expect(state.resizing(narrow, axis: .height, value: 0.001, in: bounds) == nil)
        let accepted = try #require(state.resizing(narrow, axis: .height, value: 0.01, in: bounds))
        #expect(accepted.size == CGSize(width: 16, height: 1))
        #expect(SelectionSize.pixels(for: accepted, in: bounds, image: image) != nil)
        let huge = try #require(state.resizing(narrow, axis: .height, value: .greatestFiniteMagnitude, in: bounds))
        #expect(bounds.contains(huge) && huge.width == bounds.width && huge.height > 0)
    }

    @Test func restoredFractionMustSurviveAnUnchangedField() throws {
        let stored = CGRect(x: 0, y: 0, width: 493, height: 345)
        let restored = SelectionSize.points(for: stored, in: bounds, image: image)
        let display = SelectionSize.pointText(restored.width)
        #expect(abs(restored.width - 299.805625) < 1e-10)
        #expect(SelectionSize.pointValue(display) == 299.81)
        #expect(SelectionSize.changedPoints(display, from: restored.width) == nil)
        #expect(SelectionSize.changedPoints("299.810", from: restored.width) == nil)
        #expect(SelectionSize.changedPoints("299.82", from: restored.width) == 299.82)
        #expect(SelectionSize.pixels(for: restored, in: bounds, image: image) == stored)
        let rounded = try #require(SelectionSize().resizing(restored, axis: .width, value: 299.81, in: bounds))
        #expect(SelectionSize.pixels(for: rounded, in: bounds, image: image)?.width == 494)
    }

    @Test func unlockedEditsCommitWholePointsBeforePixelConversion() throws {
        let state = SelectionSize()
        let retina = CGSize(width: bounds.width * 2, height: bounds.height * 2)
        let first = try #require(state.resizing(region, axis: .width, value: 300.1, in: bounds))
        let second = try #require(state.resizing(first, axis: .width, value: 300.4, in: bounds))
        #expect(first == region && second == region)
        #expect(second.origin == region.origin && second.height == region.height)
        #expect(SelectionSize.pixels(for: first, in: bounds, image: retina)?.width == 600)
        #expect(SelectionSize.pixels(for: second, in: bounds, image: retina)?.width == 600)
        for value in [CGFloat.zero, -.infinity, .nan, .infinity] {
            #expect(state.resizing(region, axis: .height, value: value, in: bounds) == nil)
        }
    }

    @Test func lockedEditsRoundBothDimensionsWithoutChangingTheRatioUsedForTheNextEdit() throws {
        var state = SelectionSize()
        state.toggleLock(for: region.size)
        let small = try #require(state.resizing(region, axis: .width, value: 5.5, in: bounds))
        #expect(small.size == CGSize(width: 6, height: 3))
        let big = try #require(state.resizing(small, axis: .height, value: 240, in: bounds))
        #expect(big == CGRect(x: 100, y: 180, width: 400, height: 240))
        #expect(state.resizing(region, axis: .width, value: 400, in: bounds) == big)
        state.toggleLock(for: big.size)
        #expect(state.resizing(big, axis: .height, value: 350, in: bounds)?.width == 400)
    }

    @Test func lockedHalfPointsRoundUpAfterScaling() throws {
        let square = CGRect(x: 100, y: 100, width: 100, height: 100)
        var state = SelectionSize()
        state.toggleLock(for: square.size)
        let below = CGFloat(100.5).nextDown
        for policy in [SelectionSize(), state] {
            let edited = try #require(policy.resizing(square, axis: .width, value: below, in: bounds))
            #expect(edited.size == square.size)
        }
        let start = RectangleHandle.right.point(in: square)
        let drag = SelectionSize.Adjustment(selection: square, start: start, handle: .right)
        for (width, expected): (CGFloat, CGFloat) in [(100.5, 101), (100.499999999, 100), (99.5, 100), (99.499999999, 99)] {
            let edited = try #require(state.resizing(square, axis: .width, value: width, in: bounds))
            let end = CGPoint(x: square.minX + width, y: start.y)
            let resized = try #require(state.adjusted(drag, to: end, in: bounds, image: bounds.size, committing: true))
            #expect(edited.size == CGSize(width: expected, height: expected))
            #expect(resized.size == edited.size)
        }
    }

    @Test func returningAFractionalScaleEdgeDoesNotMoveTheOppositeSide() throws {
        let display = CGRect(x: 0, y: 0, width: 800, height: 500)
        let bitmap = CGSize(width: 1200, height: 750)
        let original = CGRect(x: 133 / 1.5, y: 100, width: 100, height: 100)
        var rect = original
        for _ in 0..<8 {
            for offset: CGFloat in [-1, 1] {
                let start = RectangleHandle.left.point(in: rect)
                let drag = SelectionSize.Adjustment(selection: rect, start: start, handle: .left)
                let end = CGPoint(x: start.x + offset, y: start.y)
                rect = try #require(SelectionSize().adjusted(drag, to: end, in: display, image: bitmap, committing: true))
                let pixels = try #require(SelectionSize.pixels(for: rect, in: display, image: bitmap))
                #expect(pixels.maxX == 283)
                #expect(pixels.minX == (offset < 0 ? 131 : 133))
            }
            #expect(rect == original)
        }
    }

    @Test func steppedResizesKeepTheSamePixelAnchorAsOneDrag() throws {
        let display = CGRect(x: 0, y: 0, width: 800, height: 500)
        for scale: CGFloat in [1, 1.5, 2] {
            let bitmap = CGSize(width: display.width * scale, height: display.height * scale)
            for locked in [false, true] {
                for handle in [RectangleHandle.left, .right, .bottom, .top] {
                    let horizontal = handle == .left || handle == .right
                    let direction: CGFloat = handle == .left || handle == .top ? -1 : 1
                    let initial = CGRect(x: scale == 1 ? 100 : 133 / scale, y: 100, width: 100, height: 100)
                    var state = SelectionSize()
                    if locked { state.toggleLock(for: initial.size) }
                    func resize(_ rect: CGRect, by delta: CGFloat) throws -> CGRect {
                        let start = handle.point(in: rect)
                        let drag = SelectionSize.Adjustment(selection: rect, start: start, handle: handle)
                        let end = CGPoint(x: start.x + (horizontal ? delta * direction : 0),
                                          y: start.y + (horizontal ? 0 : delta * direction))
                        return try #require(state.adjusted(drag, to: end, in: display, image: bitmap, committing: true))
                    }
                    var stepped = initial
                    for distance: CGFloat in [1, 2, 0, -1, -2, 0, 1, 2, 3, 4, 3, 2, 1, 0] {
                        let extent = horizontal ? stepped.width : stepped.height
                        stepped = try resize(stepped, by: 100 + distance - extent)
                        let direct = try resize(initial, by: distance)
                        let crop = try #require(SelectionSize.pixels(for: stepped, in: display, image: bitmap))
                        #expect(stepped.size == direct.size)
                        #expect(crop == SelectionSize.pixels(for: direct, in: display, image: bitmap))
                        if scale == 1.5, !locked, handle == .left {
                            let width = ceil((100 + distance) * scale)
                            #expect(crop == CGRect(x: 283 - width, y: 450, width: width, height: 150))
                        }
                        if scale == 1, locked, handle == .right {
                            let side = 100 + distance
                            #expect(crop == CGRect(x: 100, y: 350 - ceil(side / 2), width: side, height: side))
                        }
                        let restored = SelectionSize.restored(from: crop, in: display, image: bitmap)
                        #expect(restored.size == stepped.size)
                        #expect(SelectionSize.pixels(for: restored, in: display, image: bitmap) == crop)
                        stepped = restored
                    }
                    #expect(stepped.size == initial.size && abs(stepped.minX - initial.minX) < 1e-9
                            && abs(stepped.minY - initial.minY) < 1e-9)
                }
            }
        }
    }

    @Test func pointEditsClampBothAxesOnANonzeroDisplay() throws {
        let display = CGRect(x: -800, y: -200, width: 800, height: 500)
        let square = CGRect(x: -250, y: 80, width: 200, height: 200)
        var state = SelectionSize()
        #expect(state.resizing(square, axis: .width, value: 750, in: display)
                == CGRect(x: -750, y: 80, width: 750, height: 200))
        #expect(state.resizing(square, axis: .height, value: 9000, in: display)
                == CGRect(x: -250, y: -200, width: 200, height: 500))
        state.toggleLock(for: square.size)
        #expect(state.resizing(square, axis: .width, value: 2000, in: display)
                == CGRect(x: -500, y: -200, width: 500, height: 500))
    }

    @Test func lockedHandleUsesOppositeAnchorAndStaysWithinSource() throws {
        var state = SelectionSize()
        state.toggleLock(for: region.size)
        let native = try #require(SelectionSize.pixels(for: region, in: bounds, image: image))
        for handle in RectangleHandle.allCases {
            let start = handle.point(in: region)
            let drag = try #require(state.adjustment(at: start, selection: region, pixels: native, toolActive: true))
            let unit = handle.point(in: CGRect(x: 0, y: 0, width: 1, height: 1))
            for distance in [0.25, 100, 9000, -9000] {
                let end = CGPoint(x: start.x + distance * (2 * unit.x - 1), y: start.y + distance * (2 * unit.y - 1))
                let next = try #require(state.adjusted(drag, to: end, in: bounds, image: image))
                #expect(bounds.insetBy(dx: -1e-9, dy: -1e-9).contains(next) && !next.isEmpty)
                #expect(abs(next.height - next.width * 0.6) < 1e-9)
                #expect(abs(next.minX + next.width * (1 - unit.x) - (region.maxX - region.width * unit.x)) < 1e-9)
                #expect(abs(next.minY + next.height * (1 - unit.y) - (region.maxY - region.height * unit.y)) < 1e-9)
                if handle == .right && distance == 100 {
                    #expect(next == CGRect(x: 100, y: 150, width: 400, height: 240))
                }
            }
        }
    }

    @Test func committingEachHandleKeepsItsOppositeEdgeInsideTheDisplay() throws {
        let state = SelectionSize()
        for handle in RectangleHandle.allCases {
            let start = handle.point(in: region)
            let drag = SelectionSize.Adjustment(selection: region, start: start, handle: handle)
            let end = CGPoint(x: start.x + 7.5, y: start.y - 12.25)
            let preview = try #require(state.adjusted(drag, to: end, in: bounds, image: bounds.size))
            let result = try #require(state.adjusted(drag, to: end, in: bounds, image: bounds.size, committing: true))
            #expect(preview.size != result.size)
            #expect(result.width == preview.width.rounded() && result.height == preview.height.rounded())
            #expect(start.x == region.minX ? result.maxX == region.maxX : result.minX == region.minX)
            #expect(start.y == region.minY ? result.maxY == region.maxY : result.minY == region.minY)
            let outside = CGPoint(x: start.x + 2000, y: start.y - 2000)
            let clamped = try #require(state.adjusted(drag, to: outside, in: bounds, image: bounds.size, committing: true))
            #expect(bounds.contains(clamped) && clamped.width >= 1 && clamped.height >= 1)
        }
    }

    @Test func fractionalOriginsAlignWithoutAddingPixelsOrChangingOldRestores() throws {
        for scale: CGFloat in [1, 2] {
            let bitmap = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            let rect = region.offsetBy(dx: 0.5 / scale, dy: 0.5 / scale)
            let adjusted = SelectionSize.aligned(rect, in: bounds, image: bitmap)
            let pixels = try #require(SelectionSize.pixels(for: adjusted, in: bounds, image: bitmap))
            #expect(abs(adjusted.minX - rect.minX) <= 0.5 / scale && abs(adjusted.minY - rect.minY) <= 0.5 / scale)
            #expect(pixels.size == CGSize(width: region.width * scale, height: region.height * scale))
            #expect(SelectionSize.restored(from: pixels, in: bounds, image: bitmap) == adjusted)
        }
        let legacy = CGRect(x: 201, y: 61, width: 815, height: 345)
        let retina = CGSize(width: bounds.width * 2, height: bounds.height * 2)
        let restored = SelectionSize.restored(from: legacy, in: bounds, image: retina)
        #expect(restored.size == CGSize(width: 407.5, height: 172.5))
        let handle = SelectionSize.Adjustment(selection: restored, start: restored.origin, handle: .bottomLeft)
        #expect(SelectionSize().adjusted(handle, to: restored.origin, in: bounds, image: retina, committing: true) == restored)
    }

    @Test func scrollFreezeRestoresEitherModeWithoutLosingLogicalPrecision() throws {
        let points = CGSize(width: 300.125, height: 180.075)
        for locked in [false, true] {
            var state = SelectionSize()
            if locked { state.toggleLock(for: points) }
            state.setFrozenPoints(points)
            state.setFrozenPoints(CGSize(width: 200, height: 7000))
            state.toggleLock(for: image)
            #expect(state.frozenPoints == points)
            #expect(state.resizing(region, axis: .width, value: 1, in: bounds) == nil)
            #expect(state.resizing(region, axis: .height, value: 1, in: bounds) == nil)
            state.setFrozenPoints(nil)
            #expect(state.lockedSize == (locked ? points : nil))
            let next = try #require(state.resizing(region, axis: .height, value: 240, in: bounds))
            #expect(abs(next.width - (locked ? 400 : 300)) < 1e-9)
            let native = CGSize(width: 1946, height: 1222)
            #expect(SelectionSize.pixels(for: next, in: bounds, image: native)?.width == (locked ? 800 : 600))
        }
    }

    @Test func ordinarySelectionRoutesDragsWithoutAnAnnotationCanvas() throws {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 500)
        let rect = SelectionSize.points(for: crop, in: bounds, image: image)
        let middle = CGPoint(x: rect.midX, y: rect.midY)
        var state = SelectionSize()
        #expect(state.handles.count == 8)
        for handle in RectangleHandle.allCases {
            let at = handle.point(in: rect)
            #expect(state.adjustment(at: at, selection: rect, pixels: crop, toolActive: false)?.handle == handle)
            #expect(state.adjustment(at: at, selection: rect, pixels: crop, toolActive: true)?.handle == handle)
        }
        #expect(state.adjustment(at: middle, selection: rect, pixels: nil, toolActive: false) == nil)
        #expect(state.adjustment(at: middle, selection: rect, pixels: crop, toolActive: true) == nil)
        #expect(state.adjustment(at: .zero, selection: rect, pixels: crop, toolActive: false) == nil)

        state.toggleLock(for: rect.size)
        let corner = CGPoint(x: rect.maxX, y: rect.maxY)
        let drag = try #require(state.adjustment(at: corner, selection: rect, pixels: crop, toolActive: false))
        let end = CGPoint(x: corner.x + 100, y: corner.y + 10)
        let enlarged = try #require(state.adjusted(drag, to: end, in: bounds, image: image))
        #expect(enlarged == CGRect(x: 50, y: 150, width: 300, height: 225))
        state.setFrozenPoints(rect.size)
        #expect(state.handles.isEmpty)
        #expect(state.adjustment(at: corner, selection: rect, pixels: crop, toolActive: false) == nil)
        #expect(state.adjustment(at: middle, selection: rect, pixels: crop, toolActive: false) == nil)
        #expect(state.adjusted(drag, to: end, in: bounds, image: image) == nil)
        state.setFrozenPoints(nil)
        #expect(state.handles.count == 8 && state.lockedSize == rect.size)
        #expect(state.adjustment(at: corner, selection: rect, pixels: crop, toolActive: false)?.handle == drag.handle)
    }

    @Test func movePreservesLogicalSizeAndCoversFractionalSourcePixels() throws {
        let rect = SelectionSize.points(for: crop, in: bounds, image: image)
        let middle = CGPoint(x: rect.midX, y: rect.midY)
        var state = SelectionSize()
        state.toggleLock(for: rect.size)
        let move = try #require(state.adjustment(at: middle, selection: rect, pixels: crop, toolActive: false))
        #expect(move.handle == nil)
        #expect(state.adjusted(move, to: middle, in: bounds, image: image) == rect)
        for offset in [0.25, 1.0] {
            let end = CGPoint(x: middle.x + offset * bounds.width / image.width, y: middle.y)
            let moved = try #require(state.adjusted(move, to: end, in: bounds, image: image))
            let pixels = try #require(SelectionSize.pixels(for: moved, in: bounds, image: image))
            #expect(moved.size == rect.size)
            #expect(pixels == CGRect(x: offset == 1 ? 101 : 100, y: 400, width: offset == 1 ? 400 : 401, height: 300))
        }
        for point in [CGPoint(x: 2000, y: -100), CGPoint(x: -200, y: 3000)] {
            let moved = try #require(state.adjusted(move, to: point, in: bounds, image: image))
            #expect(moved.size == rect.size)
            #expect(bounds.contains(moved))
            #expect(SelectionSize.pixels(for: moved, in: bounds, image: image)?.size == crop.size)
        }
    }

    @Test func nativeCropUsesIndependentAxisScales() throws {
        let rect = CGRect(origin: .zero, size: region.size)
        for (bitmap, expected) in [(bounds.size, rect.size),
                                   (CGSize(width: 1946, height: 1222), CGSize(width: 600, height: 360)),
                                   (image, CGSize(width: 494, height: 295))] {
            let crop = try #require(SelectionSize.pixels(for: rect, in: bounds, image: bitmap))
            #expect(crop == CGRect(x: 0, y: bitmap.height - expected.height, width: expected.width, height: expected.height))
        }
        let scaled = SelectionSize.pixels(for: rect, in: CGRect(x: 0, y: 0, width: 800, height: 500),
                                          image: CGSize(width: 1200, height: 750))
        #expect(scaled == CGRect(x: 0, y: 480, width: 450, height: 270))
    }

    @Test func aNewDragOutsideTheLockedSelectionStillUsesTheWindowPicker() {
        let display = CGRect(origin: .zero, size: image)
        let selection = SelectionSize.points(for: crop, in: display, image: image)
        var state = SelectionSize()
        state.toggleLock(for: crop.size)
        let otherWindow = CGRect(x: 650, y: 200, width: 400, height: 500)
        var picker = FinepinWindowSelectionController(targets: FinepinWindowTargets(frontToBack: [
            .init(id: 1, bounds: otherWindow)
        ]))
        let start = CGPoint(x: 800, y: 400)
        #expect(state.adjustment(at: start, selection: selection, pixels: crop, toolActive: false) == nil)
        picker.updatePointer(at: start, display: display, displayID: 1)
        #expect(picker.hoveredWindowID == 1)
        picker.beginPointer(at: start, display: display, displayID: 1, shiftHeld: false)
        let result = picker.endPointer(at: CGPoint(x: 950, y: 500), display: display, displayID: 1, shiftHeld: false)
        #expect(result == .region(CGRect(x: 800, y: 400, width: 150, height: 100)))
    }

    @Test func retinaOddPixelsAndFractionalDisplayScalesRoundTrip() {
        let odd = CGRect(x: 201, y: 61, width: 815, height: 345)
        for size in [image, CGSize(width: 800, height: 500), CGSize(width: 973, height: 611)] {
            let bounds = CGRect(origin: .zero, size: size)
            let rect = SelectionSize.points(for: odd, in: bounds, image: image)
            #expect(SelectionSize.pixels(for: rect, in: bounds, image: image) == odd)
        }
        #expect(SelectionSize.points(for: odd, in: CGRect(x: 0, y: 0, width: 800, height: 500), image: image)
                == CGRect(x: 100.5, y: 297, width: 407.5, height: 172.5))
    }

    @Test func fractionalEdgesStillExpandToCoverTheWholeCrop() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 500)
        let rect = CGRect(x: 9.25, y: 22.25, width: 100, height: 30)
        #expect(SelectionSize.pixels(for: rect, in: bounds, image: image)
                == CGRect(x: 18, y: 895, width: 201, height: 61))
        #expect(SelectionSize.pixels(for: rect.offsetBy(dx: 800, dy: 0), in: bounds, image: image) == nil)
    }

    @Test func labelPrefersTopLeftAndAvoidsToolbarPinAndStylePanelAtEdges() {
        let visible = CGRect(x: 0, y: 0, width: 800, height: 500)
        let size = CGSize(width: 168, height: 32)
        let normal = CGRect(x: 60, y: 70, width: 500, height: 320)
        #expect(SelectionSize.frame(size: size, beside: normal, in: visible, avoiding: []).origin == CGPoint(x: 60, y: 398))
        for selection in [visible, CGRect(x: 735, y: 15, width: 45, height: 40), CGRect(x: 0, y: 460, width: 100, height: 40)] {
            let bar = ShotToolbarLayout.frame(size: CGSize(width: 480, height: 44), beside: selection, in: visible)
            let pin = PinPlacement.buttonFrame(for: selection, avoiding: bar, in: visible)
            let style = bar.offsetBy(dx: 0, dy: bar.minY < 80 ? 50 : -50)
            let blockers = [bar, pin, style]
            let label = SelectionSize.frame(size: size, beside: selection, in: visible, avoiding: blockers)
            #expect(visible.contains(label))
            #expect(!blockers.contains { $0.intersects(label) })
        }
    }

    @Test func resizedCropPreservesMarkupInImageCoordinatesAndRedo() throws {
        let bitmap = try #require(CGContext(data: nil, width: 1600, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let source = try #require(bitmap.makeImage())
        var document = EditorDocument(crop: try #require(source.cropping(to: crop)), scale: 2,
                                      mosaic: MosaicSource(image: source), offset: crop.origin)
        let mark = CGRect(x: 40, y: 10, width: 60, height: 20)
        document.append(mark)
        document.append(mark.offsetBy(dx: 20, dy: 15))
        document.undo()
        var state = SelectionSize()
        let display = CGRect(x: 0, y: 0, width: 800, height: 500)
        let points = SelectionSize.points(for: crop, in: display, image: image)
        state.toggleLock(for: points.size)
        let next = try #require(state.resizing(points, axis: .width, value: 400, in: display))
        let resized = try #require(SelectionSize.pixels(for: next, in: display, image: image))
        let accepted = document.recrop(to: resized)
        #expect(accepted)
        #expect(document.offset == resized.origin)
        #expect(document.size == CGSize(width: 800, height: 600))
        #expect(document.markup.marks.first?.rect == mark.offsetBy(dx: 0, dy: 300))
        document.redo()
        #expect(document.markup.marks.last?.rect == mark.offsetBy(dx: 20, dy: 315))
        document.undo()
        #expect(document.markup.marks.count == 1)
    }
}
