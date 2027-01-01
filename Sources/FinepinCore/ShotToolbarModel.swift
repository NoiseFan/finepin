import CoreGraphics

/// Pure state and geometry for the region screenshot toolbar.
public enum ShotToolbarTool: String, CaseIterable, Equatable, Hashable, Sendable {
    case rectangle, circle, line, arrow, pen, highlighter, mosaic, regionHighlight, text, number
}

public enum ShotToolbarOutput: String, CaseIterable, Equatable, Hashable, Sendable {
    case editor, save, saveAs, copy
}

public enum ShotToolbarAction: Equatable, Hashable, Sendable {
    case tool(ShotToolbarTool)
    case pin
    case undo
    case redo
    case cancel
    case scroll
    case output(ShotToolbarOutput)
}

public struct ShotToolbarState: Equatable, Sendable {
    public var selectedTool: ShotToolbarTool?
    public var nextStep: Int
    public var canUndo: Bool
    public var canRedo: Bool
    public var canScroll: Bool
    public var canOutput: Bool

    public init(selectedTool: ShotToolbarTool? = nil,
                nextStep: Int = 1,
                canUndo: Bool = false,
                canRedo: Bool = false,
                canScroll: Bool = false,
                canOutput: Bool = false) {
        self.selectedTool = selectedTool
        self.nextStep = nextStep
        self.canUndo = canUndo
        self.canRedo = canRedo
        self.canScroll = canScroll
        self.canOutput = canOutput
    }
}

public enum ShotToolbarLayout {
    public static let buttonSide = 36.0
    public static let iconSide = 24.0
    public static let horizontalInset = 10.0
    public static let interButtonSpacing = 4.0
    public static let dividerWidth = 1.0
    public static let dividerInset = 10.0
    public static let toolbarHeight = 44.0

    struct Metrics: Sendable {
        let inset: CGFloat
        let gap: CGFloat
        let dividerPadding: CGFloat
        let dividerHeight: CGFloat

        func size(buttonCount: Int, dividerCount: Int) -> CGSize {
            let buttons = CGFloat(max(0, buttonCount))
            let dividers = CGFloat(max(0, dividerCount))
            let gaps = max(0, buttons + dividers - 1)
            let width = 2 * inset + buttons * buttonSide + gaps * gap
                + dividers * (dividerWidth + 2 * dividerPadding)
            return CGSize(width: width, height: toolbarHeight)
        }
    }

    static let standard = Metrics(inset: horizontalInset, gap: interButtonSpacing, dividerPadding: 0,
                                  dividerHeight: toolbarHeight - 2 * dividerInset)
    // Each 36 pt hit target already contributes 6 pt on each side of its 24 pt icon.
    static let region = Metrics(inset: 8, gap: 0, dividerPadding: 6, dividerHeight: 16)

    public static func size(buttonCount: Int, dividerCount: Int) -> (width: Double, height: Double) {
        let size = standard.size(buttonCount: buttonCount, dividerCount: dividerCount)
        return (size.width, size.height)
    }

    public static func frame(size: CGSize, beside selection: CGRect, in visibleBounds: CGRect) -> CGRect {
        let gap: CGFloat = 8
        let x = min(max(selection.maxX - size.width, visibleBounds.minX), visibleBounds.maxX - size.width)
        let below = selection.minY - gap - size.height
        let above = selection.maxY + gap
        let preferredY = below >= visibleBounds.minY ? below : above
        let y = min(max(preferredY, visibleBounds.minY), visibleBounds.maxY - size.height)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}

/// Content coordinates include the transparent native title bar. Wrapping
/// depends only on window width so changing tools never moves the image.
struct ScreenshotEditorLayout {
    static let tools: [ShotToolbarTool] = [
        .rectangle, .circle, .line, .arrow, .highlighter, .pen, .mosaic, .text, .number, .regionHighlight
    ]
    static let outputs: [(ShotToolbarOutput, CGFloat)] = [(.saveAs, 72), (.save, 112), (.copy, 56)]
    static let toolsWidth = CGFloat(tools.count) * 34 - 2
    static let historyWidth: CGFloat = 68
    static let outputWidth = outputs.reduce(CGFloat.zero) { $0 + $1.1 + 8 } - 8

    let title: CGRect
    let toolbar: CGRect
    let styles: CGRect
    let history: CGRect
    let canvas: CGRect
    let footer: CGRect

    static func initialSize(in area: CGSize) -> CGSize {
        CGSize(width: min(1000, max(420, floor(area.width * 0.9))),
               height: min(750, max(240, floor(area.height * 0.85))))
    }

    init(size: CGSize) {
        let right = size.width - 16
        let top = size.height - 32
        title = CGRect(x: 88, y: top, width: right - 88, height: 32)
        toolbar = CGRect(x: 16, y: top - 40, width: Self.toolsWidth, height: 32)
        let historyX = right - Self.historyWidth
        // The widest row includes eight presets, a custom color and a slider.
        let wrap = historyX - toolbar.maxX < 12 + 360 + 12
        let rowY = toolbar.minY - (wrap ? 40 : 0)
        let styleX = wrap ? 16 : toolbar.maxX + 12
        let historyY = historyX >= toolbar.maxX + 12 ? toolbar.minY : rowY
        history = CGRect(x: historyX, y: historyY, width: Self.historyWidth, height: 32)
        let styleEnd = historyY == rowY ? historyX - 12 : right
        styles = CGRect(x: styleX, y: rowY, width: min(360, styleEnd - styleX), height: 32)
        canvas = CGRect(x: 0, y: 40, width: size.width, height: rowY - 48)
        footer = CGRect(x: right - Self.outputWidth, y: 8, width: Self.outputWidth, height: 24)
    }
}

/// Text and mosaic keep a fixed readout while the slider is tracking.
/// Reserve the widest value up front so dragging cannot move the thumb's track.
struct EditorSizeRow {
    let swatches: [CGRect]
    let title: CGRect
    let slider: CGRect
    let value: CGRect

    init(width: CGFloat, colorCount: Int, titleWidth: CGFloat) {
        let label = ceil(titleWidth)
        let readout: CGFloat = 46
        let gap: CGFloat = 6
        let singleRow = CGFloat(colorCount) * 21 + 8
        let wrap = width - singleRow - label - readout - 2 * gap < 56
        swatches = (0..<colorCount).map { index in
            if wrap {
                if index == 8 { return CGRect(x: 76, y: 8.5, width: 15, height: 15) }
                return CGRect(x: (index % 4) * 19, y: (index / 4) * 17, width: 15, height: 15)
            }
            return CGRect(x: CGFloat(index) * 21, y: 7.5, width: 17, height: 17)
        }
        let start = colorCount == 0 ? 0 : (wrap ? (colorCount > 8 ? 103 : 84) : singleRow)
        title = CGRect(x: start, y: 7, width: label, height: 18)
        let track = title.maxX + gap
        slider = CGRect(x: track, y: 4, width: min(100, max(0, width - track - gap - readout)), height: 24)
        value = CGRect(x: slider.maxX + gap, y: 8, width: readout, height: 16)
    }
}
