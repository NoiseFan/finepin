import CoreGraphics
import Foundation

struct PanelOcclusionPixelReport: CustomStringConvertible, Equatable {
    let width: Int
    let height: Int
    let opaquePixels: Int
    let nonOpaquePixels: Int
    let nonBlackPixels: Int
    let yellowPixels: Int
    let greenPixels: Int
    let yellowDashColumns: Int
    let yellowAlternatingColumns: Int
    let centerYellowAlternatingColumns: Int

    var description: String {
        "size=\(width)x\(height) opaque=\(opaquePixels) nonOpaque=\(nonOpaquePixels) nonBlack=\(nonBlackPixels) yellow=\(yellowPixels) green=\(greenPixels) dashColumns=\(yellowDashColumns) alternating=\(yellowAlternatingColumns) centerAlternating=\(centerYellowAlternatingColumns)"
    }
}

enum PanelOcclusionPixelEvidence {
    static func validOpaqueFrame(_ report: PanelOcclusionPixelReport) -> Bool {
        report.opaquePixels == report.width * report.height && report.nonOpaquePixels == 0
    }

    static func acceptsNoOutline(_ report: PanelOcclusionPixelReport) -> Bool {
        validOpaqueFrame(report) && report.nonBlackPixels * 10 >= report.width * report.height
            && report.yellowPixels == 0 && report.greenPixels == 0
    }

    static func acceptsYellowOutline(_ report: PanelOcclusionPixelReport) -> Bool {
        validOpaqueFrame(report) && report.yellowPixels >= 4
            && report.centerYellowAlternatingColumns == 2
    }

    static func inspect(_ image: CGImage) -> PanelOcclusionPixelReport? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                        | CGBitmapInfo.byteOrder32Big.rawValue) else {
            return nil
        }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var opaque = 0
        var nonOpaque = 0
        var nonBlack = 0
        var yellow = 0
        var green = 0
        var yellowRows = Array(repeating: 0, count: width)
        var yellowPattern = Array(repeating: [Bool](repeating: false, count: height), count: width)
        for index in 0..<(width * height) {
            let pixel = pixels + index * 4
            let red = Int(pixel[0])
            let greenValue = Int(pixel[1])
            let blue = Int(pixel[2])
            let alpha = Int(pixel[3])
            guard alpha > 0 else { continue }
            if alpha == 255 { opaque += 1 } else { nonOpaque += 1 }
            if red > 4 || greenValue > 4 || blue > 4 { nonBlack += 1 }
            if alpha == 255, red >= 190, greenValue >= 145, blue <= 95 {
                yellow += 1
                yellowRows[index % width] += 1
                yellowPattern[index % width][index / width] = true
            }
            if alpha == 255, greenValue > 120, greenValue > red + 50, greenValue > blue + 30 { green += 1 }
        }
        let dashColumns = yellowRows.filter { $0 >= 4 }.count
        let alternating = yellowPattern.filter { rows in
            let transitions = zip(rows, rows.dropFirst()).filter { $0 != $1 }.count
            return rows.contains(true) && rows.contains(false) && transitions >= 2
        }.count
        let centerColumns = [max(0, width / 2 - 1), min(width - 1, width / 2)]
        let centerAlternating = Set(centerColumns).filter { column in
            let rows = yellowPattern[column]
            let matchesPhase = (0..<10).contains { phase in
                rows.enumerated().allSatisfy { index, value in value == ((index + phase) % 10 < 6) }
            }
            return yellowRows[column] >= 4 && matchesPhase
        }.count
        return PanelOcclusionPixelReport(width: width, height: height, opaquePixels: opaque,
                                         nonOpaquePixels: nonOpaque, nonBlackPixels: nonBlack,
                                         yellowPixels: yellow, greenPixels: green,
                                         yellowDashColumns: dashColumns,
                                         yellowAlternatingColumns: alternating,
                                         centerYellowAlternatingColumns: centerAlternating)
    }
}

// A successful empty query is distinct from a failed query and a malformed entry.
enum PanelRecord: Equatable, CustomStringConvertible {
    case unreadable, absent, ambiguous
    case present(id: CGWindowID?, owner: pid_t?, layer: Int?, onScreen: Bool?)

    var description: String {
        switch self {
        case .unreadable: return "record=unreadable"
        case .absent: return "record=absent"
        case .ambiguous: return "record=ambiguous"
        case let .present(id, owner, layer, onScreen):
            return "record=present cgID=\(id.map(String.init) ?? "missing") ownerPID=\(owner.map(String.init) ?? "missing")"
                + " layer=\(layer.map(String.init) ?? "missing") onScreen=\(onScreen.map(String.init) ?? "missing")"
        }
    }

    init(_ records: [[String: Any]]?) {
        guard let records else { self = .unreadable; return }
        guard let record = records.first else { self = .absent; return }
        guard records.count == 1 else { self = .ambiguous; return }
        self = .present(id: record[kCGWindowNumber as String] as? CGWindowID,
                        owner: record[kCGWindowOwnerPID as String] as? pid_t,
                        layer: record[kCGWindowLayer as String] as? Int,
                        onScreen: record[kCGWindowIsOnscreen as String] as? Bool)
    }
}

struct PanelLayerReadback: Equatable {
    var number: Int
    var record: PanelRecord
    var level: Int
    var frame: CGRect
    var top: Int
    var below: Int
    var visible: Bool
    var activeSpace: Bool
    var ownsWindow: Bool
    var ignoresMouse: Bool
}

struct PanelLayerReadbackPolicy {
    let id: CGWindowID
    let owner: pid_t
    let layer: Int
    let level: Int
    let frame: CGRect
    let point: CGPoint
    let below: Int?

    enum State: Equatable {
        case waiting, ready, blocked(String)

        func confirmed(or failure: (String) -> Error) throws -> Bool {
            if case .blocked(let reason) = self { throw failure(reason) }
            return self == .ready
        }
    }

    init(id: CGWindowID, owner: pid_t, layer: Int, level: Int, frame: CGRect, point: CGPoint, below: Int?) {
        self.id = id
        self.owner = owner
        self.layer = layer
        self.level = level
        self.frame = frame
        self.point = point
        self.below = below
    }

    private var previous: PanelLayerReadback?
    private var retiredReads = 0

    // Retry only presentation lag. An identity or level change cannot be
    // cleared by a later sample of another window.
    mutating func observe(_ sample: PanelLayerReadback) -> State {
        guard sample.number == Int(id), sample.ownsWindow else { return .blocked("appkit-id") }
        guard sample.level == level else { return .blocked("appkit-level") }
        guard !sample.ignoresMouse else { return .blocked("click-through") }
        guard sample.frame == frame, frame.contains(point) else { return .blocked("frame-or-point") }
        switch sample.record {
        case .unreadable: return .blocked("cg-unreadable")
        case .ambiguous: return .blocked("cg-count")
        case .absent:
            previous = nil
            return .waiting
        case let .present(number, pid, actualLayer, onScreen):
            guard number == id else { return .blocked("cg-id") }
            guard pid == owner else { return .blocked("cg-owner") }
            guard actualLayer == layer else { return .blocked("cg-layer") }
            guard onScreen == true, sample.visible, sample.activeSpace,
                  sample.top == Int(id), sample.below != Int(id),
                  below == nil || sample.below == below else {
                previous = nil
                return .waiting
            }
        }
        defer { previous = sample }
        return previous == sample ? .ready : .waiting
    }

    mutating func cleanup(visible: Bool, record: PanelRecord) -> State {
        let gone: Bool
        switch record {
        case .unreadable: return .blocked("cg-unreadable")
        case .ambiguous: return .blocked("cg-count")
        case .absent: gone = true
        case let .present(number, pid, _, onScreen):
            guard number == id, pid == owner, let onScreen else { return .blocked("cg-identity-or-state") }
            gone = !onScreen
        }
        retiredReads = !visible && gone ? retiredReads + 1 : 0
        return retiredReads >= 2 ? .ready : .waiting
    }

    // Register teardown before presentation or any fallible checks.
    static func withCleanup(_ body: () throws -> Void, cleanup: () throws -> Void) throws {
        let result = Result { try body() }
        do {
            try cleanup()
        } catch {
            if case .failure(let original) = result { print("ORIGINAL_FAILURE \(original)") }
            print("CLEANUP_FAILED floating-panel \(error)")
            throw error
        }
        try result.get()
    }
}
