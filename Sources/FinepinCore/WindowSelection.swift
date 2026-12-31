import CoreGraphics

/// Converts window-server rectangles into the AppKit screen coordinate space
/// used by the overlay panels. CoreGraphics window bounds use a top-left
/// origin, while AppKit views use a bottom-left origin.
enum FinepinWindowCoordinates {
    struct DisplaySpace: Equatable {
        let quartzBounds: CGRect
        let appKitFrame: CGRect
    }

    static func appKitBounds(fromQuartzBounds bounds: CGRect,
                             quartzDisplayBounds: CGRect,
                             appKitDisplayFrame: CGRect) -> CGRect {
        let scale = quartzDisplayBounds.width / max(appKitDisplayFrame.width, 1)
        return CGRect(x: appKitDisplayFrame.minX
                        + (bounds.minX - quartzDisplayBounds.minX) / scale,
                      y: appKitDisplayFrame.minY
                        + (quartzDisplayBounds.maxY - bounds.maxY) / scale,
                      width: bounds.width / scale,
                      height: bounds.height / scale)
    }

    static func appKitBounds(fromQuartzBounds bounds: CGRect,
                             spaces: [DisplaySpace]) -> CGRect {
        spaces.compactMap { space -> CGRect? in
            let segment = bounds.intersection(space.quartzBounds)
            guard !segment.isNull, !segment.isEmpty else { return nil }
            return appKitBounds(fromQuartzBounds: segment,
                                quartzDisplayBounds: space.quartzBounds,
                                appKitDisplayFrame: space.appKitFrame)
        }.reduce(CGRect.null) { $0.union($1) }
    }

    static func appKitBounds(fromQuartzBounds bounds: CGRect,
                             primaryDisplayMaxY: CGFloat) -> CGRect {
        CGRect(x: bounds.minX,
               y: primaryDisplayMaxY - bounds.maxY,
               width: bounds.width,
               height: bounds.height)
    }
}

/// A frozen window entry used while a screenshot picker is waiting for input.
/// Entries are ordered from front to back, matching the snapshot used for the
/// picker background. Only visible surfaces participate in hit testing.
struct FinepinWindowTargets {
    static let minimumWindowSide: CGFloat = 40

    enum Target: Equatable {
        case desktop
        case blocked
        case window(UInt32)
    }

    struct Entry: Equatable {
        let id: UInt32
        let bounds: CGRect
        enum Disposition { case skipped, blocking, selectable }
        let disposition: Disposition
        let passThroughAreas: [CGRect]
        var isSelectable: Bool { disposition == .selectable }

        init(id: UInt32, bounds: CGRect, visible: Bool = true, excluded: Bool = false,
             minimized: Bool = false, fullyTransparent: Bool = false, blockingSurface: Bool = false,
             passThroughAreas: [CGRect] = []) {
            self.passThroughAreas = passThroughAreas
            self.id = id
            self.bounds = bounds
            if !visible || minimized || fullyTransparent || excluded {
                disposition = .skipped
            } else if blockingSurface || bounds.width < minimumWindowSide || bounds.height < minimumWindowSide {
                disposition = .blocking
            } else {
                disposition = .selectable
            }
        }
    }

    private var frontToBack: [Entry]

    init(frontToBack: [Entry]) {
        self.frontToBack = frontToBack.filter { $0.disposition != .skipped }
    }

    mutating func exclude(_ id: UInt32) {
        frontToBack.removeAll { $0.id == id }
    }

    func selected(_ ids: Set<UInt32>) -> [Entry] {
        frontToBack.reversed().filter { $0.isSelectable && ids.contains($0.id) }
    }

    func highlights(for ids: Set<UInt32>, on display: CGRect) -> [CGRect] {
        selected(ids).compactMap { localBounds(of: $0, on: display) }
    }

    /// `point` is local to `display`. The returned target follows the frozen
    /// front-to-back order, so a blocking surface prevents a window below it
    /// from becoming a candidate.
    func target(at point: CGPoint, from display: CGRect) -> Target? {
        guard CGRect(origin: .zero, size: display.size).contains(point) else { return nil }
        guard let window = frontWindow(at: point, from: display) else { return .desktop }
        return window.isSelectable ? .window(window.id) : .blocked
    }

    func highlight(at point: CGPoint, on display: CGRect) -> CGRect? {
        guard CGRect(origin: .zero, size: display.size).contains(point),
              let window = frontWindow(at: point, from: display), window.isSelectable else { return nil }
        return localBounds(of: window, on: display)
    }

    private func localBounds(of window: Entry, on display: CGRect) -> CGRect? {
        let clipped = window.bounds.intersection(display)
        guard !clipped.isEmpty else { return nil }
        return clipped.offsetBy(dx: -display.minX, dy: -display.minY)
    }

    private func frontWindow(at point: CGPoint, from display: CGRect) -> Entry? {
        let location = CGPoint(x: display.minX + point.x, y: display.minY + point.y)
        return frontToBack.first { entry in
            entry.bounds.contains(location) && !entry.passThroughAreas.contains { $0.contains(location) }
        }
    }
}

struct FinepinWindowSelection {
    private(set) var ids: Set<UInt32> = []
    private(set) var displayID: UInt32?

    func accepts(_ displayID: UInt32) -> Bool {
        self.displayID == nil || self.displayID == displayID
    }

    mutating func toggle(_ id: UInt32, on displayID: UInt32) {
        guard accepts(displayID) else { return }
        if !ids.insert(id).inserted { ids.remove(id) }
        self.displayID = ids.isEmpty ? nil : displayID
    }

    mutating func take() -> Set<UInt32> {
        defer { self = Self() }
        return ids
    }
}

struct FinepinWindowSelectionController {
    enum Action: Equatable {
        case ignored
        case region(CGRect)
        case desktop(CGPoint)
        case toggled(Set<UInt32>)
        case confirmed(Set<UInt32>, displayID: UInt32)
        case selectionFailed
    }

    private(set) var selection = FinepinWindowSelection()
    private(set) var isSelectingMultiple = false
    private var hover: (id: UInt32, displayID: UInt32)?
    var hoveredWindowID: UInt32? { hover?.id }

    private var targets: FinepinWindowTargets
    private let dragThreshold: CGFloat
    private var pointerDown: PointerDown?
    private var shiftReleasePending = false

    private struct PointerDown {
        let point: CGPoint
        let displayID: UInt32
        let target: FinepinWindowTargets.Target?
        let shiftHeld: Bool
        var movedPastThreshold = false
    }

    init(targets: FinepinWindowTargets, dragThreshold: CGFloat = RegionCaptureSession.dragThreshold) {
        self.targets = targets
        self.dragThreshold = dragThreshold
    }

    var selectedWindowIDs: Set<UInt32> { selection.ids }

    func highlights(on display: CGRect, displayID: UInt32) -> (selected: [CGRect], hovered: CGRect?) {
        guard selection.accepts(displayID) else { return ([], nil) }
        let selected = selection.ids.isEmpty ? [] : targets.highlights(for: selection.ids, on: display)
        guard let hover, hover.displayID == displayID, !selection.ids.contains(hover.id) else {
            return (selected, nil)
        }
        return (selected, targets.highlights(for: [hover.id], on: display).first)
    }

    /// Remove a closed window from hit testing immediately. Keep its ID in the
    /// pending group until confirmation so a partial selection cannot succeed.
    mutating func exclude(_ id: UInt32) {
        targets.exclude(id)
        if hoveredWindowID == id { hover = nil }
    }

    /// Shift enters multi-select only while the pointer is up. A normal
    /// pointer gesture keeps its original mode even if Shift is pressed later.
    mutating func setShiftHeld(_ held: Bool, pointerIsDown: Bool = false) -> Action {
        if pointerIsDown || pointerDown != nil {
            if !held { shiftReleasePending = true }
            return .ignored
        }
        isSelectingMultiple = held
        guard !held else { return .ignored }
        return selection.ids.isEmpty ? .ignored : confirmSelection()
    }

    mutating func updatePointer(at point: CGPoint, display: CGRect, displayID: UInt32) {
        guard pointerDown == nil else { return }
        guard isSelectingMultiple ? selection.accepts(displayID) : true else {
            hover = nil
            return
        }
        if case let .window(id) = targets.target(at: point, from: display) {
            hover = (id, displayID)
        } else {
            hover = nil
        }
    }

    mutating func beginPointer(at point: CGPoint, display: CGRect, displayID: UInt32,
                               shiftHeld: Bool) {
        shiftReleasePending = false
        let target = targets.target(at: point, from: display)
        pointerDown = PointerDown(point: point, displayID: displayID, target: target,
                                  shiftHeld: shiftHeld || isSelectingMultiple)
        hover = nil
    }

    @discardableResult
    mutating func movePointer(to point: CGPoint, displayID: UInt32) -> CGRect? {
        guard var down = pointerDown, down.displayID == displayID else { return nil }
        if hypot(point.x - down.point.x, point.y - down.point.y) >= dragThreshold {
            down.movedPastThreshold = true
            pointerDown = down
        }
        guard down.movedPastThreshold, !down.shiftHeld else { return nil }
        return RegionSelectionPolicy.finalDragRect(from: down.point, to: point, wasDragging: true)
    }

    mutating func endPointer(at point: CGPoint, display: CGRect, displayID: UInt32,
                             shiftHeld: Bool) -> Action {
        // Mouse-up can be the first event reporting a drag.
        let region = movePointer(to: point, displayID: displayID)
        guard let pointerDown else { return .ignored }
        self.pointerDown = nil
        let shouldConfirm = pointerDown.shiftHeld && (!shiftHeld || shiftReleasePending)
        shiftReleasePending = false
        if let region {
            let bounds = CGRect(origin: .zero, size: display.size)
            let visible = region.intersection(bounds)
            guard !visible.isEmpty else {
                updatePointer(at: point, display: display, displayID: displayID)
                return .region(region)
            }
            let anchor = CGPoint(x: point.x < pointerDown.point.x ? 1 : 0,
                                 y: point.y < pointerDown.point.y ? 1 : 0)
            return .region(SelectionSize.rounded(visible, anchor: anchor, in: bounds))
        }
        let target = targets.target(at: point, from: display)
        if !pointerDown.shiftHeld, pointerDown.displayID == displayID,
           pointerDown.target == .desktop, target == .desktop,
           RegionSelectionPolicy.shouldTreatAsClick(from: pointerDown.point, to: point,
                                                     wasDragging: pointerDown.movedPastThreshold) {
            return .desktop(point)
        }
        guard !pointerDown.movedPastThreshold,
              pointerDown.displayID == displayID,
              selection.accepts(displayID),
              pointerDown.target == target,
              case let .window(id)? = target else {
            // An invalid gesture cannot toggle a window, but Shift still ends the group.
            if shouldConfirm { return confirmSelection() }
            updatePointer(at: point, display: display, displayID: displayID)
            return .ignored
        }

        if pointerDown.shiftHeld {
            isSelectingMultiple = true
            selection.toggle(id, on: displayID)
            if shouldConfirm { return confirmSelection() }
            // A deselected window is again a dashed candidate at mouse-up.
            if !selection.ids.contains(id) { hover = (id, displayID) }
            return .toggled(selection.ids)
        }

        return .confirmed([id], displayID: displayID)
    }

    mutating func releaseShift() -> Action {
        if pointerDown != nil {
            shiftReleasePending = true
            return .ignored
        }
        isSelectingMultiple = false
        guard !selection.ids.isEmpty else {
            selection = FinepinWindowSelection()
            return .ignored
        }
        return confirmSelection()
    }

    private mutating func confirmSelection() -> Action {
        let displayID = selection.displayID
        let ids = selection.take()
        isSelectingMultiple = false
        hover = nil
        guard !ids.isEmpty else { return .ignored }
        guard let displayID, Set(targets.selected(ids).map(\.id)) == ids else { return .selectionFailed }
        return .confirmed(ids, displayID: displayID)
    }
}
