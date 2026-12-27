import Foundation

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
        let maxX = x + width
        let maxY = y + height
        return x >= 0 && y >= 0 && maxX.isFinite && maxY.isFinite
            && maxX <= Double(display.pixelWidth)
            && maxY <= Double(display.pixelHeight)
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

    fileprivate var isValid: Bool {
        rect.fits(in: display)
    }
}

/// Stores the most recent successfully delivered region for the current app run.
///
/// The store deliberately has no UserDefaults or file representation. A process
/// restart starts with no restore candidate. Callers should update it only after
/// copy, save, or editor handoff has completed successfully. A cancelled or failed
/// output therefore leaves the previous candidate untouched.
public struct LastSelectionStore: Sendable {
    private var lastSelection: LastSelection?

    public init() {
        lastSelection = nil
    }

    public var hasSelection: Bool {
        lastSelection != nil
    }

    /// Commits a selection after a successful output operation.
    /// Invalid geometry is ignored and cannot replace a valid prior candidate.
    public mutating func commitSuccessfulOutput(_ selection: LastSelection) {
        guard selection.isValid else { return }
        lastSelection = selection
    }

    /// Returns the prior rectangle only when the display identity, pixel
    /// resolution, and scale are unchanged and the rectangle still fits.
    public func restoreCandidate(for display: DisplaySnapshot) -> SelectionRect? {
        guard let lastSelection,
              display.isValid,
              lastSelection.display.identifier == display.identifier,
              lastSelection.display.pixelWidth == display.pixelWidth,
              lastSelection.display.pixelHeight == display.pixelHeight,
              lastSelection.display.scale == display.scale,
              lastSelection.rect.fits(in: display) else {
            return nil
        }
        return lastSelection.rect
    }

    public mutating func clear() {
        lastSelection = nil
    }
}
