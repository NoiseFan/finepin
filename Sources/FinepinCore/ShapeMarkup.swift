import CoreGraphics
import Foundation

extension ShotToolbarTool {
    var annotationTool: AnnotationHandoff.Tool? {
        switch self {
        case .circle: .ellipse
        case .number: .stepNumber
        case .rectangle, .line, .arrow, .pen, .highlighter, .text, .mosaic, .regionHighlight: .init(rawValue: rawValue)
        }
    }
}

struct ShapeStyle: Codable, Equatable {
    static let palette = [0xFF4A4D, 0xFF9349, 0xFFD64B, 0x1DCF69, 0x008EF7, 0xDD3AE8, 0x000000, 0xFFFFFF]
    // Old histories used this tint for missing tool styles and for colorless mosaic payloads.
    static let legacyRed = 0xFF3B30
    var rgb = palette[0]
    var width = 4
    var valid: Bool { (0...0xFFFFFF).contains(rgb) && (1...9999).contains(width) }
    var validHighlight: Bool { (0...0xFFFFFF).contains(rgb) && (0...9999).contains(width) }
    var hex: String { String(format: "#%06X", rgb) }
    var color: CGColor {
        CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    static func draggedWidth(from initial: Int, dx: CGFloat, dy: CGFloat, minimum: Int = 1) -> Int {
        min(9999, max(minimum, initial + Int((dx + dy) / 4)))
    }
}

struct ShapeMark: Codable, Equatable {
    enum Geometry: Equatable {
        case rectangle(CGRect)
        case ellipse(CGRect)
        case regionHighlight(CGRect)
        case mosaic(CGRect)
        case line(LineGeometry)
        case freehand(FreehandGeometry)
        case arrow(ArrowGeometry)
        case text(TextAnnotation)
        case step(StepAnnotation)
    }

    let geometry: Geometry
    let style: ShapeStyle

    init(rect: CGRect, style: ShapeStyle) {
        self.geometry = .rectangle(rect)
        self.style = style
    }

    init(ellipse rect: CGRect, style: ShapeStyle) {
        geometry = .ellipse(rect)
        self.style = style
    }

    init(highlight rect: CGRect, style: ShapeStyle) {
        geometry = .regionHighlight(rect)
        self.style = style
    }

    var highlight: CGRect? {
        if case .regionHighlight(let rect) = geometry { return rect }
        return nil
    }

    var isMosaic: Bool {
        if case .mosaic = geometry { return true }
        return false
    }

    init(mosaic rect: CGRect, block: Int) {
        geometry = .mosaic(rect)
        style = ShapeStyle(rgb: ShapeStyle.legacyRed, width: block)
    }

    init(freehand: FreehandGeometry, style: ShapeStyle) {
        geometry = .freehand(freehand)
        self.style = style
    }

    init(line: LineGeometry, style: ShapeStyle) {
        geometry = .line(line)
        self.style = style
    }

    var shaft: LineGeometry? {
        switch geometry {
        case .line(let line): line
        case .arrow(let arrow): arrow.line
        default: nil
        }
    }

    init(arrow: ArrowGeometry, style: ShapeStyle) {
        self.geometry = .arrow(arrow)
        self.style = style
    }

    init(step: StepAnnotation, style: ShapeStyle) {
        geometry = .step(step)
        self.style = style
    }

    var step: StepAnnotation? {
        if case .step(let step) = geometry { return step }
        return nil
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
    private enum CodingKeys: CodingKey { case rect, ellipse, line, arrow, text, mosaic, regionHighlight, freehand, step, style }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        style = try container.decode(ShapeStyle.self, forKey: .style)
        guard [.rect, .ellipse, .line, .arrow, .text, .mosaic, .regionHighlight, .freehand, .step].filter(container.contains).count == 1 else {
            throw AnnotationHandoff.ValidationError.invalidHistory
        }
        if container.contains(.step) {
            geometry = try .step(container.decode(StepAnnotation.self, forKey: .step))
        } else if container.contains(.ellipse) {
            geometry = try .ellipse(container.decode(CGRect.self, forKey: .ellipse))
        } else if container.contains(.freehand) {
            geometry = try .freehand(container.decode(FreehandGeometry.self, forKey: .freehand))
        } else if container.contains(.regionHighlight) {
            geometry = try .regionHighlight(container.decode(CGRect.self, forKey: .regionHighlight))
        } else if container.contains(.mosaic) {
            geometry = try .mosaic(container.decode(CGRect.self, forKey: .mosaic))
        } else if container.contains(.text) {
            geometry = try .text(container.decode(TextAnnotation.self, forKey: .text))
        } else if container.contains(.line) {
            geometry = try .line(container.decode(LineGeometry.self, forKey: .line))
        } else if container.contains(.arrow) {
            geometry = try .arrow(container.decode(ArrowGeometry.self, forKey: .arrow))
        } else {
            geometry = try .rectangle(container.decode(CGRect.self, forKey: .rect))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(style, forKey: .style)
        switch geometry {
        case .freehand(let stroke): try container.encode(stroke, forKey: .freehand)
        case .mosaic(let rect): try container.encode(rect, forKey: .mosaic)
        case .regionHighlight(let rect): try container.encode(rect, forKey: .regionHighlight)
        case .ellipse(let rect): try container.encode(rect, forKey: .ellipse)
        case .rectangle(let rect): try container.encode(rect, forKey: .rect)
        case .step(let step): try container.encode(step, forKey: .step)
        case .text(let text): try container.encode(text, forKey: .text)
        case .line(let line): try container.encode(line, forKey: .line)
        case .arrow(let arrow): try container.encode(arrow, forKey: .arrow)
        }
    }

    var rect: CGRect? {
        switch geometry {
        case .freehand(let stroke): stroke.bounds(width: CGFloat(style.width))
        case .ellipse(let rect), .rectangle(let rect), .mosaic(let rect), .regionHighlight(let rect): rect
        default: nil
        }
    }

    var movableGuide: CGRect? {
        switch geometry {
        case .ellipse, .freehand: rect
        default: nil
        }
    }

    /// Outer radius in view points, shared by rendering and hit testing.
    static let handleRadius: CGFloat = 6

    static func guide(in rect: CGRect, unit: CGFloat) -> CGPath {
        let radius = min(2 * unit, rect.width / 2, rect.height / 2)
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    static func hitsGuide(in bounds: CGRect, at point: CGPoint, scale: CGFloat) -> Bool {
        guard scale > 0, scale.isFinite else { return false }
        let unit = 1 / scale
        let radius = unit / 2
        // A square inset of half the stroke would discard the rounded corners.
        // Keep the full corner radius for the exact dashed-path check.
        let inset = 2 * unit + radius
        guard bounds.insetBy(dx: -radius, dy: -radius).contains(point),
              !bounds.insetBy(dx: inset, dy: inset).contains(point) else { return false }
        return guide(in: bounds, unit: unit)
            .copy(dashingWithPhase: 0, lengths: [3 * unit, 2 * unit])
            .copy(strokingWithWidth: unit, lineCap: .butt, lineJoin: .miter, miterLimit: 10).contains(point)
    }

    var handles: [(CGPoint, ShapeGesture.Handle)] {
        switch geometry {
        case .text, .freehand, .step: []
        case .ellipse(let rect), .rectangle(let rect), .mosaic(let rect), .regionHighlight(let rect):
            RectangleHandle.allCases.map { ($0.point(in: rect), .rectangle($0)) }
        case .line(let line): [(line.start, .endpoint(.start)), (line.end, .endpoint(.end))]
        case .arrow(let arrow): [(arrow.start, .endpoint(.start)), (arrow.end, .endpoint(.end))]
        }
    }

    func offset(by delta: CGSize) -> Self {
        switch geometry {
        case .step(let step): Self(step: step.offset(by: delta), style: style)
        case .text(let text):
            Self(text: TextAnnotation(id: text.id,
                                      origin: CGPoint(x: text.origin.x + delta.width, y: text.origin.y + delta.height),
                                      content: text.content, scale: text.scale), style: style)
        case .mosaic(let rect):
            Self(mosaic: rect.offsetBy(dx: delta.width.rounded(), dy: delta.height.rounded()), block: style.width)
        case .ellipse(let rect): Self(ellipse: rect.offsetBy(dx: delta.width, dy: delta.height), style: style)
        case .rectangle(let rect): Self(rect: rect.offsetBy(dx: delta.width, dy: delta.height), style: style)
        case .regionHighlight(let rect): Self(highlight: rect.offsetBy(dx: delta.width, dy: delta.height), style: style)
        case .freehand(let stroke): Self(freehand: stroke.offset(by: delta), style: style)
        case .line(let line): Self(line: line.offset(by: delta), style: style)
        case .arrow(let arrow): Self(arrow: arrow.offset(by: delta), style: style)
        }
    }

    var valid: Bool {
        guard highlight == nil ? style.valid : style.validHighlight else { return false }
        switch geometry {
        case .step(let step): return step.valid && ShapeStyle.palette.contains(style.rgb)
        case .text(let text): return text.valid && (8...144).contains(style.width)
        case .freehand(let stroke): return stroke.valid && style.width >= stroke.kind.minimumWidth
        case .line(let line): return line.valid
        case .arrow(let arrow): return arrow.valid
        case .mosaic(let rect):
            guard MosaicSource.sizes.contains(style.width), rect == rect.integral else { return false }
            fallthrough
        case .ellipse(let rect), .rectangle(let rect), .regionHighlight(let rect):
            return rect.width > 0 && rect.height > 0 && rect == rect.standardized
                && [rect.minX, rect.maxX, rect.minY, rect.maxY].allSatisfy(\.isFinite)
        }
    }

    func hiddenByCrop(_ size: CGSize?) -> Bool {
        guard let size else { return false }
        let crop = CGRect(origin: .zero, size: size)
        let width = CGFloat(style.width)
        switch geometry {
        case .mosaic(let rect):
            return rect.intersection(crop).isEmpty
        case .regionHighlight(let rect):
            return rect.intersection(crop).isEmpty
        case .step(let step): return !step.visible(in: crop)
        case .text(let text):
            return text.bounds(style: style).intersection(crop).isEmpty
        case .ellipse(let rect):
            return EllipseGeometry(bounds: rect).hidden(in: crop, width: width)
        case .rectangle(let rect):
            // A crop entirely inside a hollow rectangle sees none of its stroke.
            let outer = rect.insetBy(dx: -width / 2, dy: -width / 2)
            if outer.intersection(crop).isEmpty { return true }
            return min(rect.width, rect.height) > width && rect.insetBy(dx: width / 2, dy: width / 2).contains(crop)
        case .freehand(let stroke): return stroke.hidden(in: crop, width: width)
        case .line(let line):
            return line.hidden(in: crop, width: width)
        case .arrow(let arrow):
            return arrow.line.hidden(in: crop, width: width, wings: arrow.wings)
        }
    }

    func hits(_ point: CGPoint, tolerance: CGFloat, toolActive: Bool = true) -> Bool {
        if let step { return step.hits(point) }
        if case .text(let text) = geometry { return text.bounds(style: style).contains(point) }
        var radius = max(CGFloat(style.width) / 2, tolerance)
        if case .ellipse(let rect) = geometry { return EllipseGeometry(bounds: rect).hits(point, radius: radius) }
        if case .freehand(let stroke) = geometry { return stroke.hits(point, radius: radius) }
        if case .line(let line) = geometry { return line.hits(point, radius: radius) }
        if case .arrow(let arrow) = geometry { return arrow.hits(point, radius: radius) }
        guard let rect else { return false }
        if case .mosaic = geometry {
            if !toolActive, rect.contains(point) { return true }
            radius = tolerance * 1.5
        } else if case .regionHighlight = geometry {
            if !toolActive, rect.contains(point) { return true }
            radius = max(radius, tolerance * 1.5)
            if radius == 0 { return false }
        }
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
        let ellipseStyle: ShapeStyle?
        let lineStyle: ShapeStyle?
        let penStyle: ShapeStyle?
        let highlighterStyle: ShapeStyle?
        let arrowStyle: ShapeStyle?
        let textStyle: ShapeStyle?
        let stepColor: Int?
        let mosaicBlock: Int?
        let highlightStyle: ShapeStyle?
        let editingHighlight: Bool?
        let tool: AnnotationHandoff.Tool?
        let selected: Int?
    }

    private var changes: [Change] = []
    private var cursor = 0
    private(set) var marks: [ShapeMark] = []
    var selected: Int? {
        didSet { if selected != oldValue { editingHighlight = false } }
    }
    // History replay can select a mark for its handles without making it an
    // implicit style target. Only an explicit hit or a new stroke does that.
    private var editingHighlight = false
    private var highlightStyle = ShapeStyle(width: 0)
    private var rectangleStyle = ShapeStyle()
    private var ellipseStyle = ShapeStyle()
    private var lineStyle = ShapeStyle()
    private var penStyle = ShapeStyle()
    private var highlighterStyle = ShapeStyle(rgb: ShapeStyle.palette[2], width: 20)
    private var arrowStyle = ShapeStyle()
    private var stepColor = ShapeStyle.palette[0]
    private var textStyle = ShapeStyle(width: 24)
    private var mosaicBlock = MosaicSource.initialSize
    var tool: AnnotationHandoff.Tool = .rectangle {
        didSet { if tool != oldValue { editingHighlight = false } }
    }
    var style: ShapeStyle {
        get {
            switch tool {
            case .ellipse: ellipseStyle
            case .line: lineStyle
            case .pen: penStyle
            case .highlighter: highlighterStyle
            case .arrow: arrowStyle
            case .stepNumber: ShapeStyle(rgb: stepColor)
            case .text: textStyle
            case .mosaic: ShapeStyle(rgb: ShapeStyle.legacyRed, width: mosaicBlock)
            case .regionHighlight: highlightStyle
            default: rectangleStyle
            }
        }
        set {
            switch tool {
            case .ellipse: ellipseStyle = newValue
            case .line: lineStyle = newValue
            case .pen: penStyle = newValue
            case .highlighter:
                highlighterStyle = newValue
                highlighterStyle.width = min(9999, max(FreehandGeometry.Kind.highlighter.minimumWidth, newValue.width))
            case .arrow: arrowStyle = newValue
            case .stepNumber: stepColor = newValue.rgb
            case .text: textStyle = newValue
            case .mosaic: mosaicBlock = min(64, max(4, newValue.width))
            case .regionHighlight: highlightStyle = newValue
            default: rectangleStyle = newValue
            }
        }
    }
    var hasMosaic: Bool {
        marks.contains(where: \.isMosaic)
    }
    var canUndo: Bool { cursor > 0 }
    var canRedo: Bool { cursor < changes.count }

    init() {}

    init(history: AnnotationHandoff.History, tint: String) throws {
        let invalid = AnnotationHandoff.ValidationError.invalidHistory
        guard let rgb = Int(tint.dropFirst(), radix: 16) else { throw invalid }
        style.rgb = rgb
        // The original empty and CGRect-only formats also lack these two fields.
        arrowStyle.rgb = ShapeStyle.legacyRed
        textStyle.rgb = ShapeStyle.legacyRed
        let data = history.encodedAnnotations
        if data.isEmpty {
            guard history.undoCount == 0, history.redoCount == 0 else { throw invalid }
            return
        }
        let decoder = JSONDecoder()
        var selection: Int?
        var restoreTarget = false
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
            if let ellipse = payload.ellipseStyle { ellipseStyle = ellipse }
            if let line = payload.lineStyle { lineStyle = line }
            if let pen = payload.penStyle { penStyle = pen }
            if let highlighter = payload.highlighterStyle { highlighterStyle = highlighter }
            if let arrow = payload.arrowStyle { arrowStyle = arrow }
            if let color = payload.stepColor { stepColor = color }
            if let text = payload.textStyle { textStyle = text }
            mosaicBlock = payload.mosaicBlock ?? MosaicSource.initialSize
            if let highlight = payload.highlightStyle { highlightStyle = highlight }
            restoreTarget = payload.editingHighlight == true
            tool = payload.tool ?? .rectangle
            guard rectangleStyle.valid, ellipseStyle.valid, lineStyle.valid, arrowStyle.valid,
                  ShapeStyle.palette.contains(stepColor), textStyle.valid, (8...144).contains(textStyle.width),
                  MosaicSource.sizes.contains(mosaicBlock), highlightStyle.validHighlight,
                  penStyle.valid, highlighterStyle.valid, highlighterStyle.width >= FreehandGeometry.Kind.highlighter.minimumWidth,
                  [.rectangle, .ellipse, .line, .arrow, .pen, .highlighter, .text, .mosaic, .regionHighlight, .stepNumber].contains(tool),
                  style.rgb == rgb else { throw invalid }
            selection = payload.selected
        }
        guard history.undoCount <= changes.count, changes.count - history.undoCount == history.redoCount else { throw invalid }
        for change in changes {
            guard change.index >= 0, change.index <= marks.count,
                  change.before != change.after, change.after?.valid != false,
                  validStepChange(from: change.before, to: change.after) else { throw invalid }
            if let original = change.before {
                guard marks.indices.contains(change.index), marks[change.index] == original else { throw invalid }
            }
            redo()
        }
        while cursor > history.undoCount { undo() }
        if let selection, !marks.indices.contains(selection) { throw invalid }
        selected = selection
        if restoreTarget {
            beginHighlightEdit()
            guard editingHighlight else { throw invalid }
        }
    }

    func history() throws -> AnnotationHandoff.History {
        let payload = Payload(changes: changes, style: rectangleStyle, ellipseStyle: ellipseStyle,
                              lineStyle: lineStyle,
                              penStyle: penStyle, highlighterStyle: highlighterStyle, arrowStyle: arrowStyle,
                              textStyle: textStyle, stepColor: stepColor, mosaicBlock: mosaicBlock, highlightStyle: highlightStyle,
                              editingHighlight: editingHighlight, tool: tool, selected: selected)
        return try .init(revision: UInt64(changes.count), undoCount: cursor, redoCount: changes.count - cursor,
                         encodedAnnotations: JSONEncoder().encode(payload))
    }

    mutating func commit(_ mark: ShapeMark?, replacing index: Int?) {
        guard mark?.valid != false else { return }
        let previous = index.map { marks[$0] }
        guard previous != mark, validStepChange(from: previous, to: mark) else { return }
        changes.removeSubrange(cursor...)
        changes.append(Change(index: index ?? marks.count, before: previous, after: mark))
        redo()
        if mark?.highlight != nil { beginHighlightEdit() }
    }

    mutating func beginHighlightEdit() {
        editingHighlight = tool == .regionHighlight && selected.flatMap { marks[$0].highlight } != nil
    }

    var selectedHighlight: ShapeMark? {
        guard editingHighlight, let selected else { return nil }
        return marks[selected]
    }

    mutating func setHighlightStyle(_ value: ShapeStyle) {
        guard tool == .regionHighlight, value.validHighlight else { return }
        highlightStyle = value
        if let rect = selectedHighlight?.highlight {
            commit(ShapeMark(highlight: rect, style: value), replacing: selected)
        }
    }

    /// Carry tool choices across a new crop or image without transferring
    /// strokes, selection or undo history.
    var stylesOnly: ShapeMarkup {
        var result = ShapeMarkup()
        result.rectangleStyle = rectangleStyle
        result.ellipseStyle = ellipseStyle
        result.lineStyle = lineStyle
        result.penStyle = penStyle
        result.highlighterStyle = highlighterStyle
        result.arrowStyle = arrowStyle
        result.textStyle = textStyle
        result.mosaicBlock = mosaicBlock
        result.highlightStyle = highlightStyle
        return result
    }

    /// Direct live pins omit ordinary annotations but must never drop a
    /// redaction. Replay edits in order to remap mixed deletion/redo indices.
    func redactionsOnly() -> ShapeMarkup {
        var result = stylesOnly
        result.tool = .mosaic
        var order: [Bool] = []
        var applied = 0
        for (number, change) in changes.enumerated() {
            let index = change.index
            let isMask: Bool
            if let after = change.after, case .mosaic = after.geometry { isMask = true } else { isMask = false }
            let wasMask = change.before != nil && order[index]
            if wasMask || isMask {
                let target = order.prefix(index).filter { $0 }.count
                let edit = Change(index: target, before: wasMask ? change.before : nil,
                                  after: isMask ? change.after : nil)
                result.changes.append(edit)
                if number < cursor { applied += 1 }
            }
            if change.before == nil { order.insert(isMask, at: index) }
            else if change.after == nil { order.remove(at: index) }
            else { order[index] = isMask }
        }
        while result.cursor < applied { result.redo() }
        result.selected = nil
        return result
    }

    mutating func clearHiddenSelection(in size: CGSize) {
        if let selected, !marks.indices.contains(selected) || marks[selected].hiddenByCrop(size) {
            self.selected = nil
        }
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
            if insert || mark.highlight == nil { editingHighlight = false }
            selected = index
            if editingHighlight, mark.highlight != nil { highlightStyle = mark.style }
        } else {
            marks.remove(at: index)
            selected = nil
        }
    }

    /// A crop change moves the coordinate origin, never the annotation on the
    /// original screenshot. Translate undo and redo as well, including hidden marks.
    mutating func translateOrigin(by delta: CGSize) {
        guard delta != .zero else { return }
        changes = changes.map {
            Change(index: $0.index, before: $0.before?.offset(by: delta), after: $0.after?.offset(by: delta))
        }
        marks = marks.map { $0.offset(by: delta) }
    }

    func handle(at point: CGPoint, scale: CGFloat, imageSize: CGSize?) -> ShapeGesture.Target? {
        guard scale.isFinite, scale > 0 else { return nil }
        if let imageSize, point.x < 0 || point.y < 0 || point.x > imageSize.width || point.y > imageSize.height {
            return nil
        }
        if let selected, !marks[selected].hiddenByCrop(imageSize) {
            if mosaicsAboveSelection.contains(where: { $0.contains(point) }) { return nil }
            // Small rectangles have overlapping targets. Prefer the closest
            // visible center and retain the first handle only for exact ties.
            var nearest: ShapeGesture.Handle?
            var best = CGFloat.infinity
            for (anchor, handle) in marks[selected].handles {
                let distance = hypot(anchor.x - point.x, anchor.y - point.y) * scale
                guard distance <= ShapeMark.handleRadius, distance < best else { continue }
                if let imageSize {
                    // A clipped rim is draggable. A tangent with no visible area is not.
                    let dx = max(0, -anchor.x, anchor.x - imageSize.width)
                    let dy = max(0, -anchor.y, anchor.y - imageSize.height)
                    guard hypot(dx, dy) * scale < ShapeMark.handleRadius else { continue }
                }
                nearest = handle
                best = distance
            }
            if let nearest { return .resize(selected, nearest) }
        }
        return nil
    }

    // Mosaic handles remain available for editing overlapping redactions.
    // Other marks must not expose their hidden geometry through the controls.
    var mosaicsAboveSelection: [CGRect] {
        guard let selected, !marks[selected].isMosaic else { return [] }
        return marks.dropFirst(selected + 1).compactMap { $0.isMosaic ? $0.rect : nil }
    }

    func hit(at point: CGPoint, scale: CGFloat, imageSize: CGSize? = nil, toolActive: Bool = true) -> ShapeGesture.Target? {
        if let handle = handle(at: point, scale: scale, imageSize: imageSize) { return handle }
        for tolerance in [CGFloat.zero, 4 / scale] {
            for index in marks.indices.reversed() {
                let mark = marks[index]
                if mark.hits(point, tolerance: tolerance, toolActive: toolActive), !mark.hiddenByCrop(imageSize) {
                    return .move(index)
                }
                // The interior accepts new drawing with an active tool, but
                // must never pick a stroke behind the visible mosaic.
                if case .mosaic(let rect) = mark.geometry, rect.contains(point) { break }
            }
        }
        // Real strokes and their hit tolerances take precedence over guides.
        if let selected, let rect = marks[selected].movableGuide,
           !marks[selected].hiddenByCrop(imageSize), !mosaicsAboveSelection.contains(where: { $0.contains(point) }),
           ShapeMark.hitsGuide(in: rect, at: point, scale: scale) {
            return .move(selected)
        }
        return nil
    }
}
