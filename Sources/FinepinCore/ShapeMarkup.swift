import CoreGraphics
import Foundation

struct ShapeStyle: Codable, Equatable {
    static let palette = [0xFF3B30, 0xFF9500, 0xFFCC00, 0x34C759, 0x007AFF, 0xAF52DE, 0x000000, 0xFFFFFF]
    var rgb = palette[0]
    var width = 4
    var valid: Bool { (0...0xFFFFFF).contains(rgb) && (1...9999).contains(width) }
    var hex: String { String(format: "#%06X", rgb) }
    var color: CGColor {
        CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    static func draggedWidth(from initial: Int, dx: CGFloat, dy: CGFloat) -> Int {
        min(9999, max(1, initial + Int((dx + dy) / 4)))
    }
}

struct ShapeMark: Codable, Equatable {
    enum Geometry: Equatable {
        case rectangle(CGRect)
        case arrow(ArrowGeometry)
        case text(TextAnnotation)
    }

    let geometry: Geometry
    let style: ShapeStyle

    init(rect: CGRect, style: ShapeStyle) {
        self.geometry = .rectangle(rect)
        self.style = style
    }

    init(arrow: ArrowGeometry, style: ShapeStyle) {
        self.geometry = .arrow(arrow)
        self.style = style
    }

    init(text: TextAnnotation, style: ShapeStyle) {
        geometry = .text(text)
        self.style = style
    }

    var text: TextAnnotation? {
        if case .text(let text) = geometry { return text }
        return nil
    }

    // Keep the existing rectangle history encoding readable without fabricating
    // a bounding rectangle for a directed segment.
    private enum CodingKeys: CodingKey { case rect, arrow, text, style }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        style = try container.decode(ShapeStyle.self, forKey: .style)
        if container.contains(.text) {
            guard !container.contains(.rect), !container.contains(.arrow) else {
                throw AnnotationHandoff.ValidationError.invalidHistory
            }
            geometry = try .text(container.decode(TextAnnotation.self, forKey: .text))
        } else if container.contains(.arrow) {
            guard !container.contains(.rect) else { throw AnnotationHandoff.ValidationError.invalidHistory }
            geometry = try .arrow(container.decode(ArrowGeometry.self, forKey: .arrow))
        } else {
            geometry = try .rectangle(container.decode(CGRect.self, forKey: .rect))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(style, forKey: .style)
        switch geometry {
        case .rectangle(let rect): try container.encode(rect, forKey: .rect)
        case .text(let text): try container.encode(text, forKey: .text)
        case .arrow(let arrow): try container.encode(arrow, forKey: .arrow)
        }
    }

    var rect: CGRect? {
        if case .rectangle(let rect) = geometry { return rect }
        return nil
    }

    var handles: [(CGPoint, ShapeGesture.Handle)] {
        switch geometry {
        case .text: []
        case .rectangle(let rect):
            RectangleHandle.allCases.map { ($0.point(in: rect), .rectangle($0)) }
        case .arrow(let arrow):
            [(arrow.start, .arrow(.start)), (arrow.end, .arrow(.end))]
        }
    }

    func offset(by delta: CGSize) -> Self {
        switch geometry {
        case .text: self
        case .rectangle(let rect): Self(rect: rect.offsetBy(dx: delta.width, dy: delta.height), style: style)
        case .arrow(let arrow): Self(arrow: arrow.offset(by: delta), style: style)
        }
    }

    var valid: Bool {
        guard style.valid else { return false }
        switch geometry {
        case .text(let text): return text.valid && (8...144).contains(style.width)
        case .arrow(let arrow): return arrow.valid
        case .rectangle(let rect):
            return rect.width > 0 && rect.height > 0 && rect == rect.standardized
                && [rect.minX, rect.maxX, rect.minY, rect.maxY].allSatisfy(\.isFinite)
        }
    }

    func hits(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        let radius = max(CGFloat(style.width) / 2, tolerance)
        if case .text(let text) = geometry { return text.bounds(style: style).contains(point) }
        if case .arrow(let arrow) = geometry { return arrow.hits(point, radius: radius) }
        guard case .rectangle(let rect) = geometry else { return false }
        let dx = min(abs(point.x - rect.minX), abs(point.x - rect.maxX))
        let dy = min(abs(point.y - rect.minY), abs(point.y - rect.maxY))
        return point.x >= rect.minX - radius && point.x <= rect.maxX + radius
            && point.y >= rect.minY - radius && point.y <= rect.maxY + radius
            && (dx <= radius || dy <= radius)
    }
}

struct ShapeMarkup {
    /// Indices are stable during a gesture. A command stores only the changed
    /// mark and its stack position, including both sides of an edit.
    private struct Change: Codable {
        let index: Int
        let before: ShapeMark?
        let after: ShapeMark?
    }

    private struct Payload: Codable {
        let changes: [Change]
        let style: ShapeStyle
        let arrowStyle: ShapeStyle?
        let textStyle: ShapeStyle?
        let tool: AnnotationHandoff.Tool?
        let selected: Int?
    }

    private var changes: [Change] = []
    private var cursor = 0
    private(set) var marks: [ShapeMark] = []
    var selected: Int?
    private var rectangleStyle = ShapeStyle()
    private var arrowStyle = ShapeStyle()
    private var textStyle = ShapeStyle(width: 24)
    var tool: AnnotationHandoff.Tool = .rectangle
    var style: ShapeStyle {
        get {
            switch tool {
            case .arrow: arrowStyle
            case .text: textStyle
            default: rectangleStyle
            }
        }
        set {
            switch tool {
            case .arrow: arrowStyle = newValue
            case .text: textStyle = newValue
            default: rectangleStyle = newValue
            }
        }
    }
    var canUndo: Bool { cursor > 0 }
    var canRedo: Bool { cursor < changes.count }

    init() {}

    init(history: AnnotationHandoff.History, tint: String) throws {
        let invalid = AnnotationHandoff.ValidationError.invalidHistory
        guard let rgb = Int(tint.dropFirst(), radix: 16) else { throw invalid }
        style.rgb = rgb
        let data = history.encodedAnnotations
        if data.isEmpty {
            guard history.undoCount == 0, history.redoCount == 0 else { throw invalid }
            return
        }
        let decoder = JSONDecoder()
        var selection: Int?
        if let oldRects = try? decoder.decode([CGRect].self, from: data) {
            // Original editor payloads contained only creation operations.
            style.width = 3
            for (index, rect) in oldRects.enumerated() {
                changes.append(Change(index: index, before: nil, after: ShapeMark(rect: rect, style: style)))
            }
        } else {
            let payload = try decoder.decode(Payload.self, from: data)
            changes = payload.changes
            rectangleStyle = payload.style
            arrowStyle = payload.arrowStyle ?? ShapeStyle()
            textStyle = payload.textStyle ?? ShapeStyle(width: 24)
            tool = payload.tool ?? .rectangle
            guard rectangleStyle.valid, arrowStyle.valid, textStyle.valid, (8...144).contains(textStyle.width),
                  [.rectangle, .arrow, .text].contains(tool),
                  style.rgb == rgb else { throw invalid }
            selection = payload.selected
        }
        guard history.undoCount <= changes.count, changes.count - history.undoCount == history.redoCount else { throw invalid }
        for change in changes {
            guard change.index >= 0, change.index <= marks.count,
                  change.before != change.after, change.after?.valid != false else { throw invalid }
            if let original = change.before {
                guard marks.indices.contains(change.index), marks[change.index] == original else { throw invalid }
            }
            redo()
        }
        while cursor > history.undoCount { undo() }
        if let selection, !marks.indices.contains(selection) { throw invalid }
        selected = selection
    }

    func history() throws -> AnnotationHandoff.History {
        let payload = Payload(changes: changes, style: rectangleStyle, arrowStyle: arrowStyle,
                              textStyle: textStyle, tool: tool, selected: selected)
        return try .init(revision: UInt64(changes.count), undoCount: cursor, redoCount: changes.count - cursor,
                         encodedAnnotations: JSONEncoder().encode(payload))
    }

    mutating func commit(_ mark: ShapeMark?, replacing index: Int?) {
        guard mark?.valid != false else { return }
        let previous = index.map { marks[$0] }
        guard previous != mark else { return }
        changes.removeSubrange(cursor...)
        changes.append(Change(index: index ?? marks.count, before: previous, after: mark))
        redo()
    }

    mutating func deleteSelection() {
        if let selected { commit(nil, replacing: selected) }
    }

    mutating func undo() {
        guard canUndo else { return }
        cursor -= 1
        let change = changes[cursor]
        apply(change.before, at: change.index, insert: change.after == nil)
    }

    mutating func redo() {
        guard canRedo else { return }
        let change = changes[cursor]
        apply(change.after, at: change.index, insert: change.before == nil)
        cursor += 1
    }

    private mutating func apply(_ mark: ShapeMark?, at index: Int, insert: Bool) {
        if let mark {
            if insert { marks.insert(mark, at: index) } else { marks[index] = mark }
            selected = index
        } else {
            marks.remove(at: index)
            selected = nil
        }
    }

    func hit(at point: CGPoint, scale: CGFloat, imageSize: CGSize? = nil) -> ShapeGesture.Target? {
        if let selected {
            // Small rectangles have overlapping targets. Prefer the closest
            // visible center and retain the first handle only for exact ties.
            var nearest: ShapeGesture.Handle?
            var best = CGFloat.infinity
            for (anchor, handle) in marks[selected].handles {
                if let imageSize {
                    let circle = CGRect(origin: anchor, size: .zero).insetBy(dx: -4 / scale, dy: -4 / scale)
                    guard circle.intersects(CGRect(origin: .zero, size: imageSize)) else { continue }
                }
                let distance = hypot(anchor.x - point.x, anchor.y - point.y) * scale
                if distance <= 6 && distance < best {
                    nearest = handle
                    best = distance
                }
            }
            if let nearest { return .resize(selected, nearest) }
        }
        for tolerance in [CGFloat.zero, 4 / scale] {
            if let index = marks.indices.reversed().first(where: { marks[$0].hits(point, tolerance: tolerance) }) {
                return .move(index)
            }
        }
        return nil
    }
}
