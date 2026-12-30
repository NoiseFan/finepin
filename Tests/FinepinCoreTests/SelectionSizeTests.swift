import CoreGraphics
import Testing
@testable import FinepinCore

struct SelectionSizeTests {
    private let crop = CGRect(x: 100, y: 400, width: 400, height: 300)
    private let image = CGSize(width: 1600, height: 1000)

    @Test func onlyPositiveWholePixelsAreAccepted() {
        for text in ["", "0", "-1", "+3", "0x10", "3.1", "3 4", "S", "200\n", String(repeating: "9", count: 60)] {
            #expect(SelectionSize.value(text) == nil)
        }
        #expect(SelectionSize.value("0010") == 10)
    }

    @Test func unlockedChangesOneSideAndPreservesLowerLeft() {
        let state = SelectionSize()
        #expect(state.resizing(crop, axis: .width, value: 800, image: image)
                == CGRect(x: 100, y: 400, width: 800, height: 300))
        #expect(state.resizing(crop, axis: .height, value: 600, image: image)
                == CGRect(x: 100, y: 100, width: 400, height: 600))
        #expect(state.resizing(crop, axis: .height, value: 0, image: image) == nil)
    }

    @Test func lockedEditsRetainTheOriginalRatioAcrossRoundingThenUnlock() throws {
        var state = SelectionSize()
        state.toggleLock(for: crop.size)
        let small = try #require(state.resizing(crop, axis: .width, value: 5, image: image))
        #expect(small.size == CGSize(width: 5, height: 4))
        let big = try #require(state.resizing(small, axis: .height, value: 600, image: image))
        #expect(big == CGRect(x: 100, y: 100, width: 800, height: 600))
        state.toggleLock(for: big.size)
        #expect(state.resizing(big, axis: .height, value: 350, image: image)?.width == 800)
    }

    @Test func translateBeforeClippingAndFitBothAxesWhenLocked() {
        var state = SelectionSize()
        #expect(state.resizing(crop, axis: .width, value: 1550, image: image)
                == CGRect(x: 50, y: 400, width: 1550, height: 300))
        #expect(state.resizing(crop, axis: .height, value: Int.max, image: image)
                == CGRect(x: 100, y: 0, width: 400, height: 1000))
        let square = CGRect(x: 1100, y: 30, width: 400, height: 400)
        state.toggleLock(for: square.size)
        #expect(state.resizing(square, axis: .width, value: 2000, image: image)
                == CGRect(x: 600, y: 0, width: 1000, height: 1000))
    }

    @Test func scrollFreezeIgnoresGrowthEditsAndLockChangesAndRestoresEitherMode() {
        for locked in [false, true] {
            var state = SelectionSize()
            if locked { state.toggleLock(for: crop.size) }
            let points = CGSize(width: 200, height: 150)
            state.setFrozenPoints(points)
            state.setFrozenPoints(CGSize(width: 200, height: 7000))
            state.toggleLock(for: image)
            #expect(state.frozenPoints == points)
            #expect(state.resizing(crop, axis: .width, value: 1, image: image) == nil)
            #expect(state.resizing(crop, axis: .height, value: 1, image: image) == nil)
            #expect(state.dragging(crop, handle: .zero, delta: CGSize(width: 9, height: 6), image: image) == nil)
            state.setFrozenPoints(nil)
            #expect(state.lockedSize == (locked ? crop.size : nil))
            #expect(state.resizing(crop, axis: .width, value: 800, image: image)?.height == (locked ? 600 : 300))
        }
    }

    @Test func lockedHandleUsesOppositeAnchorAndStaysWithinSource() throws {
        var state = SelectionSize()
        state.toggleLock(for: crop.size)
        let side = try #require(state.dragging(crop, handle: CGPoint(x: 1, y: 0.5),
                                               delta: CGSize(width: 400, height: 0), image: image))
        #expect(side == CGRect(x: 100, y: 250, width: 800, height: 600))
        for handle in RectangleHandle.allCases {
            let point = handle.point(in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let delta = CGSize(width: 9000 * (point.x - 0.5), height: 9000 * (point.y - 0.5))
            let next = try #require(state.dragging(crop, handle: point, delta: delta, image: image))
            #expect(CGRect(origin: .zero, size: image).contains(next))
            #expect(abs(next.height - next.width * 0.75) <= 0.5)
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

        state.toggleLock(for: crop.size)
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
        #expect(state.handles.count == 8 && state.lockedSize == crop.size)
        #expect(state.adjustment(at: corner, selection: rect, pixels: crop, toolActive: false)?.handle == drag.handle)
    }

    @Test func movePreservesLockedPixelsOnFractionalScalesAndStopsAtEdges() throws {
        let bounds = CGRect(x: 0, y: 0, width: 973, height: 611)
        let rect = SelectionSize.points(for: crop, in: bounds, image: image)
        var state = SelectionSize()
        state.toggleLock(for: crop.size)
        let middle = CGPoint(x: rect.midX, y: rect.midY)
        let move = try #require(state.adjustment(at: middle, selection: rect, pixels: crop, toolActive: false))
        #expect(move.handle == nil)
        #expect(state.adjusted(move, to: middle, in: bounds, image: image) == rect)
        for point in [CGPoint(x: 320.3, y: 205.1), CGPoint(x: 2000, y: -100), CGPoint(x: -200, y: 3000)] {
            let moved = try #require(state.adjusted(move, to: point, in: bounds, image: image))
            let pixels = try #require(SelectionSize.pixels(for: moved, in: bounds, image: image))
            #expect(CGRect(origin: .zero, size: image).contains(pixels))
            #expect(pixels.size == crop.size && pixels.origin != crop.origin)
            #expect(state.resizing(pixels, axis: .height, value: 450, image: image)?.width == 600)
        }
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
        state.toggleLock(for: crop.size)
        let resized = try #require(state.resizing(crop, axis: .width, value: 800, image: image))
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
