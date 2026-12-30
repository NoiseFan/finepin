import CoreGraphics
import Foundation

/// Immutable, tightly packed, top-to-bottom RGBA. Neither the capture buffer nor
/// the mutable context survives decoding a frame.
struct ScrollStitchFrame: Sendable {
    let width: Int
    let height: Int
    let pixels: Data
    let rows: [Int]

    static func bitmap(width: Int, height: Int, data: UnsafeMutableRawPointer? = nil) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: data, width: width, height: height, bitsPerComponent: 8,
                         bytesPerRow: width * 4, space: space,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    init?(_ image: CGImage) {
        let width = image.width, height = image.height
        let stride = width * 4
        guard !image.isMask else { return nil }
        var pixels = Data(count: stride * height)
        let success = pixels.withUnsafeMutableBytes { bytes in
            guard let context = Self.bitmap(width: width, height: height, data: bytes.baseAddress) else {
                return false
            }
            context.setBlendMode(.copy)
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard success else { return nil }
        self.width = width
        self.height = height
        self.pixels = pixels
        let inset = Self.edgeInset(width)
        rows = pixels.withUnsafeBytes { bytes in
            (0..<height).map { y in
                var hash = Hasher()
                let start = y * stride + inset * 4
                let end = (y + 1) * stride - inset * 4
                hash.combine(bytes: UnsafeRawBufferPointer(rebasing: bytes[start..<end]))
                return hash.finalize()
            }
        }
    }

    // Scrollbars can appear or move along either edge. Keep these pixels in
    // the actual image, but never let them drive alignment.
    private static func edgeInset(_ width: Int) -> Int { min(24, width / 16) }

    // Permit isolated hover pixels, never a percentage of a large viewport.
    static let noiseBudget = 4

    /// Returns the length of the continuous agreement starting at the given
    /// edge. Each discrepancy consumes part of one budget for the whole span.
    func agreeingRows(with old: Self, in range: Range<Int>, shift: Int = 0, fromBottom: Bool = false) -> Int {
        let inset = Self.edgeInset(width)
        let length = (width - 2 * inset) * 4
        return pixels.withUnsafeBytes { current in
            old.pixels.withUnsafeBytes { previous in
                var remaining = Self.noiseBudget
                for i in 0..<range.count {
                    let y = fromBottom ? range.upperBound - i - 1 : range.lowerBound + i
                    let offset = (y * width + inset) * 4
                    let a = current.baseAddress! + offset
                    let b = previous.baseAddress! + offset + shift * width * 4
                    if memcmp(a, b, length) == 0 { continue }
                    for x in stride(from: 0, to: length, by: 4) {
                        if a.loadUnaligned(fromByteOffset: x, as: UInt32.self) !=
                            b.loadUnaligned(fromByteOffset: x, as: UInt32.self) {
                            if remaining == 0 { return i }
                            remaining -= 1
                        }
                    }
                }
                return range.count
            }
        }
    }
}

enum ScrollStitchMatcher {
    struct Match {
        let displacement: Int
        /// Rows of the incoming frame verified against the reference.
        let overlap: Range<Int>
    }

    static func match(_ current: ScrollStitchFrame, after previous: ScrollStitchFrame, top: Int) -> Match? {
        let bottom = current.agreeingRows(with: previous, in: top..<current.height, fromBottom: true)
        let body = top..<(current.height - bottom)
        guard body.count >= max(16, current.height / 3) else { return nil }

        // Accept at most half a body of motion. Shorter matches still veto
        // ambiguous or reverse movement, even outside the acceptance window.
        guard let forward = alignments(current, after: previous, body: body),
              forward.count == 1, let shift = forward.first, shift * 2 <= body.count,
              alignments(previous, after: current, body: body)?.isEmpty == true else { return nil }
        let overlap = top..<(body.upperBound - shift)
        let band = overlap.count * 2 / 5
        guard hasMotion(previous, current, in: overlap.prefix(band)),
              hasMotion(previous, current, in: overlap.suffix(band)) else { return nil }
        return Match(displacement: shift, overlap: overlap)
    }

    private static func hasMotion(_ old: ScrollStitchFrame, _ new: ScrollStitchFrame, in band: Range<Int>) -> Bool {
        var first: Int?
        for row in band where old.rows[row] != new.rows[row] {
            if let first, first != new.rows[row] { return true }
            first = new.rows[row]
        }
        return false
    }

    private static func alignments(_ current: ScrollStitchFrame, after old: ScrollStitchFrame,
                                   body: Range<Int>) -> [Int]? {
        // Every plausible overlap contains this prefix. With at most k changed
        // pixels, at least one of k+1 different rows MUST match exactly. Prefer
        // rare rows so a common background doesn't generate every displacement.
        let minimum = max(8, (body.count + 2) / 3)
        let locations = Dictionary(grouping: body) { old.rows[$0] }
        let anchors = body.prefix(minimum).sorted {
            (locations[current.rows[$0]]?.count ?? 0) < (locations[current.rows[$1]]?.count ?? 0)
        }.prefix(ScrollStitchFrame.noiseBudget + 1)
        var candidates = Set<Int>()
        for row in anchors {
            for index in locations[current.rows[row]] ?? [] {
                let shift = index - row
                if shift > 0 && shift <= body.count - minimum {
                    candidates.insert(shift)
                    // Fail closed on underconstrained, highly repetitive spans.
                    guard candidates.count <= 128 else { return nil }
                }
            }
        }

        var matches = [Int]()
        for shift in candidates {
            let overlap = body.lowerBound..<(body.upperBound - shift)
            if current.agreeingRows(with: old, in: overlap, shift: shift) == overlap.count {
                matches.append(shift)
                if matches.count == 2 { break }
            }
        }
        return matches
    }
}
