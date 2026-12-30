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
