import CoreGraphics
import Testing
@testable import FinepinCore

struct ScreenshotEditorLayoutTests {
    @Test func referenceWindow() {
        let size = ScreenshotEditorLayout.initialSize(in: CGSize(width: 1440, height: 960))
        #expect(size == CGSize(width: 1000, height: 750))
        let layout = ScreenshotEditorLayout(size: size)
        #expect(layout.title == CGRect(x: 88, y: 718, width: 896, height: 32))
        #expect(layout.toolbar == CGRect(x: 16, y: 678, width: 338, height: 32))
        #expect(layout.styles.origin == CGPoint(x: 366, y: 678))
        #expect(layout.history == CGRect(x: 916, y: 678, width: 68, height: 32))
        #expect(layout.canvas == CGRect(x: 0, y: 40, width: 1000, height: 630))
        #expect(layout.footer == CGRect(x: 728, y: 8, width: 256, height: 24))
        #expect(ScreenshotEditorLayout.tools == [
            .rectangle, .circle, .line, .arrow, .highlighter, .pen, .mosaic, .text, .number, .regionHighlight
        ])
        #expect(ScreenshotEditorLayout.outputs.map { $0.0 } == [.saveAs, .save, .copy])
        #expect(ScreenshotEditorLayout.outputs.map { $0.1 } == [72, 112, 56])
    }

    @Test func narrowWindowsKeepEveryGroupReachable() {
        for width in [420, 449, 450, 451, 500, 548, 620, 821, 822, 823, 960, 1000, 1920] {
            let size = CGSize(width: width, height: 240)
            let bounds = CGRect(origin: .zero, size: size)
            let layout = ScreenshotEditorLayout(size: size)
            let frames = [layout.title, layout.toolbar, layout.styles, layout.history, layout.canvas, layout.footer]
            for (index, frame) in frames.enumerated() {
                #expect(bounds.contains(frame))
                #expect(!frames.prefix(index).contains { $0.intersects(frame) })
            }
            #expect(layout.styles.width >= 308)
            #expect(layout.canvas.height >= 80)
            #expect(layout.footer.maxX == size.width - 16)
            #expect(layout.history.maxX == size.width - 16)
            #expect(layout.toolbar.width == 338 && layout.toolbar.height == 32)
            #expect(layout.history.width == 68 && layout.history.height == 32)
            let viewport = EditorViewport(pixels: CGSize(width: 520, height: 400),
                                          in: layout.canvas.insetBy(dx: 20, dy: 20))
            #expect(viewport.frame.midX == layout.canvas.midX)
            #expect(viewport.frame.midY == layout.canvas.midY)
        }
    }

    @Test func sizeReadoutsFitAlongsideNativeControls() {
        for width: CGFloat in [308, 320, 340, 349, 350, 360] {
            // English and Chinese label budgets, including a legacy custom color.
            for (count, label) in [(0, 112), (0, 76), (8, 64), (8, 32), (9, 64), (9, 32)] {
                let row = EditorSizeRow(width: width, colorCount: count, titleWidth: CGFloat(label))
                let bounds = CGRect(x: 0, y: 0, width: width, height: 32)
                let frames = row.swatches + [row.title, row.slider, row.value]
                #expect(row.swatches.count == count)
                #expect(row.title.width >= CGFloat(label))
                #expect(row.title.maxX < row.slider.minX && row.slider.maxX < row.value.minX)
                #expect(row.slider.width >= 56 && row.value.width >= 46)
                for (index, frame) in frames.enumerated() {
                    #expect(bounds.contains(frame))
                    #expect(!frames.prefix(index).contains { $0.intersects(frame) })
                }
            }
        }
    }
}
