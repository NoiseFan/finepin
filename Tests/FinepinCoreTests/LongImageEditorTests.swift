import AppKit
import ImageIO
import Testing
@testable import FinepinCore

@MainActor
struct LongImageEditorTests {
    private func source(width: Int = 800, height: Int = 4_000,
                        surface: AnnotationHandoff.Surface = .quickActions) throws -> EditorSource {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: height - 6, width: width, height: 6))
        context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: 6))
        return try EditorSource(sessionID: UUID(), image: #require(context.makeImage()), scale: 2, surface: surface)
    }

    private func scrollView(for source: EditorSource, canvas: NSView) throws -> LongImageScrollView {
        let container = LongImageScrollView.container(for: canvas, source: source, enabled: true)
        let scroll = try #require(container as? LongImageScrollView)
        scroll.setFrameSize(CGSize(width: 512, height: 320))
        scroll.layoutSubtreeIfNeeded()
        #expect(scroll.window == nil && scroll.documentView === canvas)
        #expect(scroll.hasVerticalScroller && !scroll.hasHorizontalScroller)
        return scroll
    }

    @Test func regularAndPinEditorsKeepTheOriginalCanvas() throws {
        let canvas = NSView()
        let regular = try source()
        let pin = try source(surface: .pin)
        #expect(LongImageScrollView.container(for: canvas, source: regular, enabled: false) === canvas)
        #expect(LongImageScrollView.container(for: canvas, source: pin, enabled: false) === canvas)
        #expect(LongImageScrollView.container(for: canvas, source: pin, enabled: true) === canvas)
        #expect(canvas.superview == nil)
    }

    @Test func startsAtTopAndKeepsTailReachableAfterResize() throws {
        let canvas = NSView()
        let scroll = try scrollView(for: source(), canvas: canvas)
        #expect(scroll.documentVisibleRect.maxY == canvas.bounds.maxY)
        #expect(scroll.documentVisibleRect.minY > 0)
        #expect(canvas.bounds.width == scroll.contentSize.width)
        #expect(canvas.bounds.height == (canvas.bounds.width - 40) * 5 + 40)
        scroll.setFrameSize(CGSize(width: 700, height: 480))
        scroll.layoutSubtreeIfNeeded()
        #expect(scroll.documentVisibleRect.maxY == canvas.bounds.maxY)
        scroll.contentView.scroll(to: .zero)
        #expect(scroll.documentVisibleRect.minY == 0)
        scroll.setFrameSize(CGSize(width: 620, height: 392))
        scroll.layoutSubtreeIfNeeded()
        #expect(scroll.documentVisibleRect.minY == 0)
        #expect(canvas.bounds.height == (canvas.bounds.width - 40) * 5 + 40)
        canvas.scrollToVisible(CGRect(x: 0, y: canvas.bounds.maxY - 1, width: 1, height: 1))
        #expect(scroll.documentVisibleRect.maxY == canvas.bounds.maxY)
    }

    @Test func retainsReadingPositionAcrossWidthChanges() throws {
        let canvas = NSView()
        let scroll = try scrollView(for: source(), canvas: canvas)
        let range = canvas.bounds.height - scroll.contentSize.height
        scroll.contentView.scroll(to: CGPoint(x: 0, y: range / 4))
        for size in [CGSize(width: 611, height: 460), CGSize(width: 490, height: 240)] {
            scroll.setFrameSize(size)
            scroll.layoutSubtreeIfNeeded()
            let expected = (canvas.bounds.height - scroll.contentSize.height) / 4
            #expect(abs(scroll.documentVisibleRect.minY - expected) <= 1)
        }
    }

    @Test func fixedPointTracksScrolledPixelsUnderAutoLayout() throws {
        let canvas = NSView()
        let input = try source()
        let container = LongImageScrollView.container(for: canvas, source: input, enabled: true)
        let scroll = try #require(container as? LongImageScrollView)
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 640, height: 480))
        content.addSubview(scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -108)
        ])
        content.layoutSubtreeIfNeeded()
        #expect(scroll.frame.height == 372)
        let viewport = EditorViewport(pixels: CGSize(width: input.crop.width, height: input.crop.height),
                                      in: canvas.bounds.insetBy(dx: 20, dy: 20))
        let center = CGPoint(x: scroll.frame.midX, y: scroll.frame.midY)
        func row() -> CGFloat {
            viewport.pixel(at: canvas.convert(center, from: content)).y
        }
        #expect(row() < 300)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: (canvas.bounds.height - scroll.contentSize.height) / 2))
        #expect(abs(row() - 2_000) <= 1)
        scroll.contentView.scroll(to: .zero)
        #expect(row() > 3_700)
        content.setFrameSize(CGSize(width: 592, height: 540))
        content.layoutSubtreeIfNeeded()
        #expect(scroll.documentVisibleRect.minY == 0)
        #expect(scroll.frame.minY == 108)
    }

    @Test func singleFrameFitsAndNarrowLimitDoesNotUpscale() throws {
        let short = NSView()
        let single = try scrollView(for: source(width: 800, height: 240), canvas: short)
        #expect(short.bounds.size == single.contentSize)
        let narrow = NSView()
        let limit = try scrollView(for: source(width: 32, height: 24_000), canvas: narrow)
        #expect(narrow.bounds.height == 24_040)
        #expect(limit.documentVisibleRect.maxY == narrow.bounds.maxY)
        limit.contentView.scroll(to: .zero)
        #expect(limit.documentVisibleRect.minY == 0)
    }

    @Test func tailGestureUndoRedoAndFullResolutionPNG() throws {
        let input = try source()
        let handoff = try input.handoff(sourceDismissed: true, destinationFocused: true)
        var doc = try EditorDocument(source: input, accepted: handoff)
        #expect(doc.scale == 2 && doc.offset == .zero && doc.markup.marks.isEmpty)
        let canvas = NSView()
        let scroll = try scrollView(for: input, canvas: canvas)
        scroll.contentView.scroll(to: .zero)
        let viewport = EditorViewport(pixels: doc.size, in: canvas.bounds.insetBy(dx: 20, dy: 20))
        let visible = scroll.documentVisibleRect
        let start = CGPoint(x: visible.midX, y: viewport.frame.minY + 200 * viewport.scale)
        let end = CGPoint(x: visible.midX + 200 * viewport.scale, y: viewport.frame.minY + 48 * viewport.scale)
        #expect(visible.contains(start) && visible.contains(end))
        let size = doc.size
        let gesture = ShapeGesture(at: viewport.pixel(at: start), scale: viewport.scale, markup: &doc.markup,
                                   canCreate: true, imageSize: size)
        var stroke = try #require(gesture)
        stroke.update(to: viewport.pixel(at: end), shift: false, markup: doc.markup)
        let committed = stroke.commit(to: &doc.markup)
        #expect(committed && doc.canUndo && !doc.canRedo)
        let mark = try #require(doc.markup.marks.first?.rect)
        #expect(abs(mark.minY - 3_800) < 0.001 && abs(mark.maxY - 3_952) < 0.001)
        #expect(doc.markup.hit(at: CGPoint(x: 450, y: 3_800), scale: viewport.scale, imageSize: size) == .move(0))
        let marked = try checkPNG(doc, marked: true)
        doc.undo()
        #expect(!doc.canUndo && doc.canRedo && doc.renderedImage() === input.crop)
        _ = try checkPNG(doc, marked: false)
        doc.redo()
        let redone = try checkPNG(doc, marked: true)
        #expect(marked == redone)
    }

    private func checkPNG(_ document: EditorDocument, marked: Bool) throws -> Data {
        let png = try #require(document.outputPNG())
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 800 && image.height == 4_000)
        func pixel(_ x: Int, _ y: Int) throws -> [UInt8] {
            let sample = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
            let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                                bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return Array(Data(bytes: try #require(context.data), count: 4))
        }
        let white: [UInt8] = [255, 255, 255, 255]
        #expect(try pixel(5, 0) == [0, 0, 255, 255])
        #expect(try pixel(5, 3_999) == [0, 255, 0, 255])
        #expect(try pixel(450, 3_800) == (marked ? [255, 74, 77, 255] : white))
        #expect(try pixel(400, 3_800) == (marked ? [255, 74, 77, 255] : white))
        #expect(try pixel(450, 3_850) == white)
        #expect(try pixel(450, 200) == white)
        return png
    }
}
