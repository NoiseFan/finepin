import CoreGraphics

enum RectangleHandle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    private var x: CGFloat {
        switch self {
        case .topLeft, .left, .bottomLeft: -1
        case .topRight, .right, .bottomRight: 1
        default: 0
        }
    }
    private var y: CGFloat {
        switch self {
        case .topLeft, .top, .topRight: -1
        case .bottomLeft, .bottom, .bottomRight: 1
        default: 0
        }
    }

    func point(in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX + rect.width * x / 2, y: rect.midY + rect.height * y / 2)
    }

    func resized(_ rect: CGRect, delta: CGSize, constrained: Bool, allowFlip: Bool = true) -> CGRect {
        let moving = point(in: rect)
        let fixed = CGPoint(x: moving.x - x * rect.width, y: moving.y - y * rect.height)
        var dx = moving.x + delta.width - fixed.x
        var dy = moving.y + delta.height - fixed.y
        if !allowFlip {
            dx = x * max(1, x * dx)
            dy = y * max(1, y * dy)
        }
        var width = x == 0 ? rect.width : max(1, abs(dx))
        var height = y == 0 ? rect.height : max(1, abs(dy))
        if constrained && x != 0 && y != 0 {
            let factor = max(width / rect.width, height / rect.height)
            width = rect.width * factor
            height = rect.height * factor
        }
        return CGRect(x: x == 0 ? rect.minX : fixed.x - ((dx == 0 ? x : dx) < 0 ? width : 0),
                      y: y == 0 ? rect.minY : fixed.y - ((dy == 0 ? y : dy) < 0 ? height : 0),
                      width: width, height: height)
    }
}

/// Coordinates are always top-left crop pixels. Hit radii and minimum pointer
/// travel are measured in points, independent of editor or display zoom.
struct ShapeGesture {
    enum Handle: Equatable {
        case rectangle(RectangleHandle)
        case endpoint(LineGeometry.Endpoint)
    }

    enum Target: Equatable {
        case create
        case move(Int)
        case resize(Int, Handle)
        var index: Int? {
            switch self {
            case .create: nil
            case .move(let i), .resize(let i, _): i
            }
        }
    }

    let target: Target
    let start: CGPoint
    let scale: CGFloat
    let imageWidth: CGFloat
    private let bounds: CGRect?
    private var placement: ShapeMark?
    private let movingStep: Bool
    var placesStep: Bool { placement != nil }
    private let mosaicBlock: Int?
    private let stroke: (tool: AnnotationHandoff.Tool, style: ShapeStyle)?
    private var freehand: FreehandGeometry?
    var needsUnclampedPointer: Bool { stroke != nil || freehand != nil || movingStep }
    private(set) var last: CGPoint
    private(set) var preview: ShapeMark?

    init?(at start: CGPoint, scale: CGFloat, markup: inout ShapeMarkup, canCreate: Bool,
          imageSize: CGSize? = nil, overText: Bool = false, toolActive: Bool = true, captureScale: CGFloat = 1) {
        let hit = overText ? nil : markup.hit(at: start, scale: scale, imageSize: imageSize, toolActive: toolActive)
        markup.selected = hit?.index
        if toolActive { markup.beginHighlightEdit() }
        guard canCreate || hit != nil else { return nil }
        self.start = start
        last = start
        self.scale = scale
        imageWidth = imageSize?.width ?? 0
        bounds = imageSize.map { CGRect(origin: .zero, size: $0) }
        target = hit ?? .create
        movingStep = hit?.index.flatMap { markup.marks[$0].step } != nil
        if canCreate, markup.tool == .stepNumber, !movingStep, let number = markup.nextStepNumber {
            // A click on an ordinary shape places a badge. Dragging that shape
            // or using one of its handles always edits the existing geometry.
            switch target {
            case .resize: break
            case .move, .create:
                let step = StepAnnotation(number: number, center: start, scale: captureScale)
                placement = ShapeMark(step: step, style: markup.style)
            }
        }
        stroke = hit == nil && (markup.tool == .line || markup.tool == .arrow) ? (markup.tool, markup.style) : nil
        if hit == nil, let kind = FreehandGeometry.Kind(rawValue: markup.tool.rawValue) {
            freehand = FreehandGeometry(kind, at: start)
        }
        mosaicBlock = hit == nil && markup.tool == .mosaic ? markup.style.width : nil
    }

    mutating func update(to point: CGPoint, shift: Bool, markup: ShapeMarkup) {
        last = point
        if freehand != nil {
            // Once the pointer crosses the jitter threshold, preserve even a
            // closed loop. Releasing or toggling Shift at the last sample is inert.
            let started = preview != nil
            preview = nil
            freehand?.append(point)
            if let freehand, started || hypot(point.x - start.x, point.y - start.y) * scale >= 2 {
                preview = ShapeMark(freehand: freehand, style: markup.style)
            }
            return
        }
        if let stroke {
            let raw = LineGeometry(start: start, end: point)
            guard raw.valid else { preview = nil; return }
            let directed = shift && stroke.tool == .line ? raw.snappedTo15Degrees() : raw
            let line = bounds.map { directed.clipped(to: $0) } ?? directed
            guard line.valid else { preview = nil; return }
            if stroke.tool == .arrow {
                // Preserve the arrow's 2 pt threshold on the visible shaft.
                guard hypot(line.end.x - start.x, line.end.y - start.y) * scale >= 2 else { preview = nil; return }
                let arrow = ArrowGeometry(start: line.start, end: line.end, width: stroke.style.width, imageWidth: imageWidth)
                preview = ShapeMark(arrow: arrow, style: stroke.style)
            } else {
                preview = ShapeMark(line: line, style: stroke.style)
            }
            return
        }
        let delta = CGSize(width: point.x - start.x, height: point.y - start.y)
        if placement != nil {
            guard target != .create, hypot(delta.width, delta.height) * scale >= 2 else { return }
            placement = nil
        }
        if let mosaicBlock {
            let rect = CGRect(origin: start, size: delta).standardized
            let clipped = bounds.map { $0.intersection(rect) } ?? rect
            preview = clipped.isEmpty ? nil : ShapeMark(mosaic: clipped.integral, block: mosaicBlock)
            return
        }
        guard hypot(delta.width, delta.height) * scale >= 2 else { preview = nil; return }
        switch target {
        case .create:
            let side = max(abs(delta.width), abs(delta.height))
            let dx = shift ? (delta.width < 0 ? -side : side) : delta.width
            let dy = shift ? (delta.height < 0 ? -side : side) : delta.height
            let rect = CGRect(x: start.x, y: start.y, width: dx, height: dy).standardized
            guard !rect.isEmpty else { preview = nil; return }
            preview = switch markup.tool {
            case .ellipse: ShapeMark(ellipse: rect, style: markup.style)
            case .regionHighlight: ShapeMark(highlight: rect, style: markup.style)
            default: ShapeMark(rect: rect, style: markup.style)
            }
        case .move(let index):
            let mark = markup.marks[index]
            if let step = mark.step, let bounds {
                preview = ShapeMark(step: step.moved(by: delta, in: bounds), style: mark.style)
            } else {
                preview = mark.offset(by: delta)
            }
        case .resize(let index, let handle):
            let mark = markup.marks[index]
            switch (mark.geometry, handle) {
            case (.mosaic(let rect), .rectangle(let point)):
                let resized = point.resized(rect, delta: delta, constrained: shift, allowFlip: false)
                preview = ShapeMark(mosaic: resized.integral, block: mark.style.width)
            case (.rectangle(let rect), .rectangle(let point)):
                preview = ShapeMark(rect: point.resized(rect, delta: delta, constrained: shift), style: mark.style)
            case (.ellipse(let rect), .rectangle(let point)):
                preview = ShapeMark(ellipse: point.resized(rect, delta: delta, constrained: shift), style: mark.style)
            case (.regionHighlight(let rect), .rectangle(let point)):
                preview = ShapeMark(highlight: point.resized(rect, delta: delta, constrained: shift), style: mark.style)
            case (.line(let line), .endpoint(let endpoint)):
                let moved = line.moving(endpoint, by: delta)
                preview = moved.valid ? ShapeMark(line: moved, style: mark.style) : nil
            case (.arrow(let arrow), .endpoint(let endpoint)):
                let moved = arrow.moving(endpoint, by: delta)
                preview = moved.valid ? ShapeMark(arrow: moved, style: mark.style) : nil
            default: preview = nil
            }
        }
    }

    @discardableResult
    func commit(to markup: inout ShapeMarkup, source: MosaicSource? = nil) -> Bool {
        if let placement {
            markup.commit(placement, replacing: nil)
            return true
        }
        guard let preview else { return true }
        if case .mosaic = preview.geometry, source?.grid(for: preview.style.width) == nil { return false }
        markup.commit(preview, replacing: target.index)
        return true
    }
}
