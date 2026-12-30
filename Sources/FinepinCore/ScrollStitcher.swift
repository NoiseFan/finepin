import CoreGraphics
import Foundation

enum ScrollStitchResult: Sendable {
    case accepted(ScrollStitchSnapshot)
    case unchanged
    case rejected
    case imageLimit
}

/// The session owns the accepted value. Match off the main actor, check the
/// session/generation at the call site, then publish or discard the candidate.
/// There is no reference or canvas state here for a late match to mutate.
actor ScrollStitcher {
    func match(_ image: CGImage, against previous: ScrollStitchSnapshot?) -> ScrollStitchResult {
        guard !Task.isCancelled, image.width >= 32, image.height >= 32 else { return .rejected }
        if let previous, image.width != previous.width || image.height != previous.frame.height {
            return .rejected
        }
        let limit = ScrollStitchSnapshot.maximumHeight(forWidth: image.width)
        guard image.height <= limit else { return .imageLimit }
        guard let frame = ScrollStitchFrame(image), !Task.isCancelled else { return .rejected }
        guard let previous else { return .accepted(ScrollStitchSnapshot(first: frame)) }
        let top = frame.agreeingRows(with: previous.frame, in: 0..<frame.height)
        if top == frame.height { return .unchanged }
        guard let match = ScrollStitchMatcher.match(frame, after: previous.frame, top: top) else {
            return .rejected
        }
        guard previous.height + match.displacement <= limit else { return .imageLimit }
        guard !Task.isCancelled else { return .rejected }
        return .accepted(ScrollStitchSnapshot(previous, appending: frame, match: match))
    }
}

/// A cheap, immutable snapshot for both preview and final output. Only the
/// latest viewport is kept in full. Earlier viewports contribute sealed rows.
struct ScrollStitchSnapshot: Sendable {
    let height: Int
    var width: Int { frame.width }
    var atLimit: Bool { height == Self.maximumHeight(forWidth: width) }

    fileprivate let frame: ScrollStitchFrame
    private let firstVisibleRow: Int
    private let tiles: [Data]

    static func maximumHeight(forWidth width: Int) -> Int {
        width > 0 ? min(24_000, 40_000_000 / width) : 0
    }

    fileprivate init(first: ScrollStitchFrame) {
        height = first.height
        frame = first
        firstVisibleRow = 0
        tiles = []
    }

    fileprivate init(_ previous: Self, appending frame: ScrollStitchFrame, match: ScrollStitchMatcher.Match) {
        // Keep every accepted body pixel through the end of the overlap.
        // Only new rows and the latest footer come from the incoming frame.
        height = previous.height + match.displacement
        self.frame = frame
        firstVisibleRow = match.overlap.upperBound

        // Copy just the newly sealed rows. Bounded tiles avoid both retaining
        // a whole capture per step and copying the whole canvas on each append.
        let stride = frame.width * 4
        let capacity = stride * max(1, 256 * 1024 / stride)
        var tiles = previous.tiles
        var offset = previous.firstVisibleRow * stride
        let end = (firstVisibleRow + match.displacement) * stride
        // Shared blank lines can extend a fixed footer into the preceding
        // tile. Trim that suffix on the candidate only.
        while offset > end {
            let last = tiles.count - 1
            let trim = min(offset - end, tiles[last].count)
            tiles[last].removeLast(trim)
            if tiles[last].isEmpty { tiles.removeLast() }
            offset -= trim
        }
        while offset < end {
            if tiles.last?.count == capacity || tiles.isEmpty { tiles.append(Data()) }
            let i = tiles.count - 1
            let next = min(end, offset + capacity - tiles[i].count)
            tiles[i].append(previous.frame.pixels[offset..<next])
            offset = next
        }
        self.tiles = tiles
    }

    /// A nil bound renders at original resolution. A bounded preview samples
    /// directly from the tiles, without materializing a full-size long bitmap.
    func makeImage(maxPixelSize: Int? = nil) async -> CGImage? {
        let side = max(width, height)
        let bound = min(maxPixelSize ?? side, side)
        guard bound > 0, !Task.isCancelled else { return nil }
        let w = max(1, (width * bound + side / 2) / side)
        let h = max(1, (height * bound + side / 2) / side)
        guard let context = ScrollStitchFrame.bitmap(width: w, height: h),
              let output = context.data else { return nil }

        var baseRow = 0
        var y = 0
        for index in 0...tiles.count {
            guard !Task.isCancelled else { return nil }
            let rows = index < tiles.count ? tiles[index] : frame.pixels[(firstVisibleRow * width * 4)...]
            let endRow = baseRow + rows.count / (width * 4)
            rows.withUnsafeBytes { source in
                if bound == side {
                    (output + baseRow * width * 4).copyMemory(from: source.baseAddress!, byteCount: rows.count)
                    return
                }
                while y < h {
                    let sourceY = (2 * y + 1) * height / (2 * h)
                    if sourceY >= endRow { break }
                    let row = (sourceY - baseRow) * width
                    for x in 0..<w {
                        let sourceX = (2 * x + 1) * width / (2 * w)
                        let pixel = source.loadUnaligned(fromByteOffset: (row + sourceX) * 4, as: UInt32.self)
                        output.storeBytes(of: pixel, toByteOffset: (y * w + x) * 4, as: UInt32.self)
                    }
                    y += 1
                }
            }
            baseRow = endRow
        }
        return context.makeImage()
    }
}
