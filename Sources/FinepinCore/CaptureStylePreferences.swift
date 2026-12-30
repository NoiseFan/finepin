import Foundation

/// The settings page and the capture initializer use the same per-tool keys.
/// A color is a palette slot, so a palette update keeps the selected hue.
struct CaptureStylePreferences {
    enum Tool: String, CaseIterable {
        case rectangle, circle, line, arrow, pen, highlighter, text, mosaic, regionHighlight

        var range: ClosedRange<Int> {
            switch self {
            case .text: 8...144
            case .highlighter: FreehandGeometry.Kind.highlighter.minimumWidth...9999
            case .mosaic: MosaicSource.sizes
            case .regionHighlight: 0...9999
            default: 1...9999
            }
        }
        var initialWidth: Int {
            switch self {
            case .text: 24
            case .highlighter: 20
            case .mosaic: MosaicSource.initialSize
            case .regionHighlight: 0
            default: 4
            }
        }
        var unit: String { self == .text ? "pt" : "px" }
        var widthKey: String { "capture.style.\(rawValue).width" }
        var colorKey: String { "capture.style.\(rawValue).color" }
    }

    private let defaults: UserDefaults
    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func integer(for key: String) -> Int? {
        guard let number = defaults.object(forKey: key) as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number as? Int
    }

    func width(_ tool: Tool) -> Int {
        guard let value = integer(for: tool.widthKey), tool.range.contains(value) else { return tool.initialWidth }
        return value
    }

    func color(_ tool: Tool) -> Int {
        guard tool != .mosaic, let value = integer(for: tool.colorKey),
              ShapeStyle.palette.indices.contains(value) else { return tool == .highlighter ? 2 : 0 }
        return value
    }

    func setWidth(_ value: Int, for tool: Tool) {
        guard tool.range.contains(value), value != width(tool) else { return }
        defaults.set(value, forKey: tool.widthKey)
    }

    func setColor(_ index: Int, for tool: Tool) {
        guard tool != .mosaic, ShapeStyle.palette.indices.contains(index), index != color(tool) else { return }
        defaults.set(index, forKey: tool.colorKey)
    }

    func snapshot() -> ShapeMarkup {
        var markup = ShapeMarkup()
        for tool in Tool.allCases {
            switch tool {
            case .rectangle: markup.tool = .rectangle
            case .circle: markup.tool = .ellipse
            case .line: markup.tool = .line
            case .arrow: markup.tool = .arrow
            case .pen: markup.tool = .pen
            case .highlighter: markup.tool = .highlighter
            case .text: markup.tool = .text
            case .mosaic: markup.tool = .mosaic
            case .regionHighlight: markup.tool = .regionHighlight
            }
            markup.style = ShapeStyle(rgb: ShapeStyle.palette[color(tool)], width: width(tool))
        }
        markup.tool = .rectangle
        return markup
    }
}
