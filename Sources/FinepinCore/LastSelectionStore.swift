/// The pixel extent and identity of the frozen display canvas used by a capture.
public struct DisplaySnapshot: Equatable, Sendable {
    public let identifier: String
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let scale: Double

    public init(identifier: String, pixelWidth: Int, pixelHeight: Int, scale: Double) {
        self.identifier = identifier
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.scale = scale
    }

    fileprivate var isValid: Bool {
        !identifier.isEmpty && pixelWidth > 0 && pixelHeight > 0
            && scale.isFinite && scale > 0
    }
}

/// A committed region in the pixel coordinate space of one display snapshot.
public struct SelectionRect: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var isNonEmpty: Bool {
        [x, y, width, height].allSatisfy(\.isFinite) && width > 0 && height > 0
    }

    fileprivate func fits(in display: DisplaySnapshot) -> Bool {
        guard isNonEmpty, display.isValid else { return false }
        return x >= 0 && y >= 0
            && width <= Double(display.pixelWidth) - x
            && height <= Double(display.pixelHeight) - y
    }
}

/// The display geometry captured with a selection so it can be checked before reuse.
public struct LastSelection: Equatable, Sendable {
    public let display: DisplaySnapshot
    public let rect: SelectionRect

    public init(display: DisplaySnapshot, rect: SelectionRect) {
        self.display = display
        self.rect = rect
    }
}

/// Stores the most recent successfully delivered region for the current app run.
///
/// The store deliberately has no UserDefaults or file representation. A process
/// restart starts with no restore candidate. Only a successful region copy,
/// save or editor handoff can replace the record.
public struct LastSelectionStore: Sendable {
    public enum RegionOutput: Sendable {
        case succeeded(LastSelection)
        case cancelled
        case failed
    }

    private var lastSelection: LastSelection?

    public init() {
        lastSelection = nil
    }

    public var hasSelection: Bool {
        lastSelection != nil
    }

    public mutating func recordOutput(_ output: RegionOutput) {
        guard case let .succeeded(selection) = output else { return }
        commitSuccessfulOutput(selection)
    }

    /// Invalid geometry is ignored and cannot replace a valid prior candidate.
    public mutating func commitSuccessfulOutput(_ selection: LastSelection) {
        guard selection.rect.fits(in: selection.display) else { return }
        lastSelection = selection
    }

    /// Returns the prior rectangle only when the display identity, pixel
    /// resolution, and scale are unchanged and the rectangle still fits.
    public func restoreCandidate(for display: DisplaySnapshot) -> SelectionRect? {
        guard let lastSelection, lastSelection.display == display,
              lastSelection.rect.fits(in: display) else { return nil }
        return lastSelection.rect
    }

    public mutating func clear() {
        lastSelection = nil
    }
}
