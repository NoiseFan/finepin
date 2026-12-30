import CoreGraphics

extension PinDisplaySignature {
    /// SCDisplay reports logical points. The frozen bitmap uses backing
    /// pixels, just like the selection passed to the live crop streams.
    func captureDimensions(width: Int, height: Int) -> (width: Int, height: Int)? {
        guard frame.size == CGSize(width: width, height: height), scale.isFinite, scale > 0,
              let w = Int(exactly: frame.width * scale), let h = Int(exactly: frame.height * scale),
              w > 0, h > 0 else { return nil }
        return (w, h)
    }
}

extension PinSource {
    func matchesDisplay(width: Int, height: Int) -> Bool {
        displaySize == CGSize(width: width, height: height)
    }
}
