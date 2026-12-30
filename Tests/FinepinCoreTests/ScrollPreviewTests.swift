import CoreGraphics
import Testing
@testable import FinepinCore

struct ScrollPreviewTests {
    private let visible = CGRect(x: -960, y: 24, width: 960, height: 600)
    private let selection = CGRect(x: -780, y: 100, width: 480, height: 280)
    private let first = CGSize(width: 960, height: 560)
    private let long = CGSize(width: 960, height: 24_000)

    @Test func actionsRequireAnAcceptedImage() {
        for state in ScrollPreviewState.allCases {
            #expect(state.toolbarState(hasImage: false) == ShotToolbarState())
        }
        for state in [ScrollPreviewState.preparing, .generating] {
            #expect(state.toolbarState(hasImage: true) == ShotToolbarState())
        }
        for state in [ScrollPreviewState.manual, .automatic, .targetLeft, .stalled] {
            #expect(state.toolbarState(hasImage: true) == ShotToolbarState(canScroll: true, canOutput: true))
        }
        for state in [ScrollPreviewState.paused, .bottom, .imageLimit, .interrupted] {
            #expect(state.toolbarState(hasImage: true) == ShotToolbarState(canOutput: true))
        }
    }

    @Test func growsUpOnTheRightThenScalesTheWholeImage() {
        let short = ScrollPreviewLayout.frame(imageSize: first, beside: selection, in: visible)
        let medium = ScrollPreviewLayout.frame(imageSize: CGSize(width: 960, height: 1800),
                                               beside: selection, in: visible)
        let tall = ScrollPreviewLayout.frame(imageSize: long, beside: selection, in: visible)
        for frame in [short, medium, tall] {
            #expect(frame.minX == selection.maxX + 12)
            #expect(frame.minY == selection.minY)
            #expect(visible.contains(frame))
        }
        #expect(short.width == medium.width)
        #expect(short.height < medium.height)
        #expect(medium.width > tall.width)
        #expect(tall.maxY == visible.maxY)
        #expect(abs(tall.width / tall.height - long.width / long.height) < 0.000001)
    }

    @Test func prefersLeftAtRightEdgeAndScalesNearTop() {
        let edge = CGRect(x: -512, y: 565, width: 480, height: 59)
        let frame = ScrollPreviewLayout.frame(imageSize: first, beside: edge, in: visible)
        #expect(frame.maxX == edge.minX - 12)
        #expect(frame.minY == edge.minY)
        #expect(frame.maxY == visible.maxY)
        #expect(abs(frame.width / frame.height - first.width / first.height) < 0.000001)
    }

    @Test func insetKeepsItsMarginsAndAvoidsFullHeightControls() {
        let toolbar = ShotToolbarLayout.frame(size: CGSize(width: 216, height: 44), beside: visible, in: visible)
        let notice = ScrollPreviewLayout.noticeFrame(size: CGSize(width: 142, height: 26),
                                                      beside: toolbar, in: visible)
        for size in [first, long] {
            let frame = ScrollPreviewLayout.frame(imageSize: size, beside: visible, in: visible,
                                                  avoiding: [toolbar, notice])
            #expect(abs(frame.maxX - (visible.maxX - 12)) < 0.000001)
            #expect(frame.minY == visible.minY + 12)
            #expect(visible.contains(frame))
            #expect(!frame.intersects(toolbar))
            #expect(!frame.intersects(notice))
            #expect(abs(frame.width / frame.height - size.width / size.height) < 0.000001)
        }
    }

    @Test func noticeUsesEitherSideOrWrapsAroundTheToolbar() {
        let size = CGSize(width: 240, height: 26)
        let toolbar = CGRect(x: -500, y: 40, width: 216, height: 44)
        let left = ScrollPreviewLayout.noticeFrame(size: size, beside: toolbar, in: visible)
        #expect(left.maxX == toolbar.minX - 8)
        let edge = toolbar.offsetBy(dx: -460, dy: 0)
        let right = ScrollPreviewLayout.noticeFrame(size: size, beside: edge, in: visible)
        #expect(right.minX == edge.maxX + 8)
        let narrow = CGRect(x: -960, y: 24, width: 320, height: 480)
        for row in [edge, edge.offsetBy(dx: 0, dy: 400)] {
            let notice = ScrollPreviewLayout.noticeFrame(size: size, beside: row, in: narrow)
            #expect(narrow.contains(notice))
            #expect(!notice.intersects(row))
        }
    }

    @Test func invalidOrInvisibleContentHasNoFrame() {
        #expect(ScrollPreviewLayout.frame(imageSize: .zero, beside: selection, in: visible).isEmpty)
        #expect(ScrollPreviewLayout.frame(imageSize: long, beside: .zero, in: visible).isEmpty)
        #expect(ScrollPreviewLayout.frame(imageSize: long, beside: selection, in: .zero).isEmpty)
    }
}
