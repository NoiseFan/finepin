import CoreGraphics
import Foundation

struct RectangleStyle: Codable, Equatable {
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

struct RectangleMark: Codable, Equatable {
    var rect: CGRect
    let style: RectangleStyle
    var valid: Bool {
        style.valid && rect.width > 0 && rect.height > 0 && rect == rect.standardized
            && [rect.minX, rect.maxX, rect.minY, rect.maxY].allSatisfy(\.isFinite)
    }

    func hits(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        let radius = max(CGFloat(style.width) / 2, tolerance)
        let dx = min(abs(point.x - rect.minX), abs(point.x - rect.maxX))
        let dy = min(abs(point.y - rect.minY), abs(point.y - rect.maxY))
        return point.x >= rect.minX - radius && point.x <= rect.maxX + radius
            && point.y >= rect.minY - radius && point.y <= rect.maxY + radius
            && (dx <= radius || dy <= radius)
    }
}

struct RectangleMarkup {
    /// Indices are stable during a gesture. A command stores only the changed
    /// mark and its stack position, including both sides of an edit.
    private struct Change: Codable {
        let index: Int
        let before: RectangleMark?
        let after: RectangleMark?
    }

    private struct Payload: Codable {
        let changes: [Change]
        let style: RectangleStyle
        let selected: Int?
    }

    private var changes: [Change] = []
    private var cursor = 0
    private(set) var marks: [RectangleMark] = []
    var selected: Int?
    var style = RectangleStyle()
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
                changes.append(Change(index: index, before: nil, after: RectangleMark(rect: rect, style: style)))
            }
        } else {
            let payload = try decoder.decode(Payload.self, from: data)
            guard payload.style.valid, payload.style.rgb == rgb else { throw invalid }
            changes = payload.changes
            style = payload.style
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
        let payload = Payload(changes: changes, style: style, selected: selected)
        return try .init(revision: UInt64(changes.count), undoCount: cursor, redoCount: changes.count - cursor,
                         encodedAnnotations: JSONEncoder().encode(payload))
    }

    mutating func commit(_ mark: RectangleMark?, replacing index: Int?) {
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

    private mutating func apply(_ mark: RectangleMark?, at index: Int, insert: Bool) {
        if let mark {
            if insert { marks.insert(mark, at: index) } else { marks[index] = mark }
            selected = index
        } else {
            marks.remove(at: index)
            selected = nil
        }
    }

    func hit(at point: CGPoint, scale: CGFloat, imageSize: CGSize? = nil) -> RectangleGesture.Target? {
        if let selected {
            // Small rectangles have overlapping targets. Prefer the closest
            // visible center and retain the first handle only for exact ties.
            var nearest: RectangleHandle?
            var best = CGFloat.infinity
            for handle in RectangleHandle.allCases {
                let anchor = handle.point(in: marks[selected].rect)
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
