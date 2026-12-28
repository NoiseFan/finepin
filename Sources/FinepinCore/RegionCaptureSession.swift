import CoreGraphics

/// The user-visible phase of one region capture session.
public enum RegionCapturePhase: Equatable, Sendable {
    case idle
    case waiting(DisplaySnapshot)
    case selected(LastSelection)
    case saving(LastSelection)
    case failed(LastSelection)
    case succeeded(RegionCaptureOutput)
    case cancelled
}

public enum RegionCaptureOutput: Equatable, Sendable {
    case pngSaved
    case copiedToClipboard
}

/// Pure state for the region capture path. AppKit and ScreenCaptureKit stay in
/// the controller, while the transitions that must survive retries remain
/// executable in SwiftPM tests.
public struct RegionCaptureSession: Equatable, Sendable {
    public static let dragThreshold: CGFloat = 4

    public private(set) var phase: RegionCapturePhase = .idle

    public init() {}

    public var selection: LastSelection? {
        switch phase {
        case let .selected(selection), let .saving(selection), let .failed(selection):
            return selection
        case .idle, .waiting, .succeeded, .cancelled:
            return nil
        }
    }

    public var canRetry: Bool {
        if case .failed = phase { return true }
        return false
    }

    public mutating func begin(display: DisplaySnapshot) {
        phase = .waiting(display)
    }

    @discardableResult
    public mutating func select(_ selection: LastSelection) -> Bool {
        guard selection.rect.fitsForSession(in: selection.display) else { return false }
        switch phase {
        case .waiting, .selected, .failed:
            break
        case .idle, .saving, .succeeded, .cancelled:
            return false
        }
        phase = .selected(selection)
        return true
    }

    @discardableResult
    public mutating func beginSaving() -> Bool {
        guard let selection else { return false }
        guard case .selected = phase else { return false }
        phase = .saving(selection)
        return true
    }

    @discardableResult
    public mutating func failSaving() -> Bool {
        guard let selection, case .saving = phase else { return false }
        phase = .failed(selection)
        return true
    }

    @discardableResult
    public mutating func retrySaving() -> Bool {
        guard let selection, case .failed = phase else { return false }
        phase = .saving(selection)
        return true
    }

    public mutating func cancelSaving() {
        guard let selection else { return }
        guard case .saving = phase else { return }
        phase = .selected(selection)
    }

    @discardableResult
    public mutating func succeed(_ output: RegionCaptureOutput) -> Bool {
        guard selection != nil, case .saving = phase else { return false }
        phase = .succeeded(output)
        return true
    }

    public mutating func cancel() {
        phase = .cancelled
    }

    public mutating func reset() {
        phase = .idle
    }
}

public enum RegionSelectionPolicy {
    public static func acceptedDrag(from start: CGPoint, to end: CGPoint) -> CGRect? {
        let distance = hypot(end.x - start.x, end.y - start.y)
        guard distance >= RegionCaptureSession.dragThreshold else { return nil }
        let rect = CGRect(x: min(start.x, end.x),
                          y: min(start.y, end.y),
                          width: abs(end.x - start.x),
                          height: abs(end.y - start.y))
        guard rect.width > 0, rect.height > 0 else { return nil }
        return rect
    }

    public static func allowsFullScreen(mouseButtonsDown: Int, hasModifier: Bool) -> Bool {
        mouseButtonsDown == 0 && !hasModifier
    }

    /// The threshold gates entering a drag. Once a drag has started, releasing
    /// below the threshold still submits the final pointer rectangle.
    public static func finalDragRect(from start: CGPoint,
                                     to end: CGPoint,
                                     wasDragging: Bool) -> CGRect? {
        if wasDragging {
            return CGRect(x: min(start.x, end.x),
                          y: min(start.y, end.y),
                          width: abs(end.x - start.x),
                          height: abs(end.y - start.y))
        }
        return acceptedDrag(from: start, to: end)
    }

    public static func shouldTreatAsClick(from start: CGPoint,
                                          to end: CGPoint,
                                          wasDragging: Bool) -> Bool {
        !wasDragging && start == end
    }
}

private extension SelectionRect {
    func fitsForSession(in display: DisplaySnapshot) -> Bool {
        guard [x, y, width, height].allSatisfy({ $0.isFinite }),
              width > 0, height > 0,
              x >= 0, y >= 0,
              display.pixelWidth > 0, display.pixelHeight > 0,
              display.scale.isFinite, display.scale > 0 else { return false }
        return width <= Double(display.pixelWidth) - x
            && height <= Double(display.pixelHeight) - y
    }
}
