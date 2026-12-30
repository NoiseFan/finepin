import CoreGraphics

/// Prefer excluding the process so newly shown controls are also excluded.
/// Without a process descriptor require every pinned panel to be accounted
/// for by the window enumeration before taking another snapshot.
enum PinCaptureFilter: Equatable {
    case process
    case windows(Set<CGWindowID>)
    case unavailable

    static func choose(hasApplication: Bool, pinned: Set<CGWindowID>,
                       enumerated: Set<CGWindowID>, owned: Set<CGWindowID>) -> Self {
        if hasApplication { return .process }
        guard pinned.isSubset(of: enumerated) else { return .unavailable }
        return .windows(pinned.union(owned))
    }
}
