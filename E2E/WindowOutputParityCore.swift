import Foundation

struct WindowOutputPixelSurface: Equatable {
    let width: Int
    let height: Int
    let rgba: [UInt8]

    init(width: Int, height: Int, rgba: [UInt8]) throws {
        guard width > 0, height > 0, rgba.count == width * height * 4 else {
            throw WindowOutputParityError.invalidSurface
        }
        self.width = width
        self.height = height
        self.rgba = rgba
    }
}

enum WindowOutputParityError: Error, CustomStringConvertible {
    case invalidSurface
    case insufficientOutputs
    case dimensionsMismatch(expected: String, actual: String)
    case pixelMismatch(index: Int, expected: String, actual: String)
    case nonOpaque(index: Int, alpha: UInt8)

    var description: String {
        switch self {
        case .invalidSurface: return "window-parity invalid-surface"
        case .insufficientOutputs: return "window-parity expected=at-least-two-outputs"
        case .dimensionsMismatch(let expected, let actual):
            return "window-parity dimensions expected=\(expected) actual=\(actual)"
        case .pixelMismatch(let index, let expected, let actual):
            return "window-parity pixel index=\(index) expected=\(expected) actual=\(actual)"
        case .nonOpaque(let index, let alpha):
            return "window-parity alpha index=\(index) expected=255 actual=\(alpha)"
        }
    }
}

enum WindowOutputParityCore {
    enum OutputDecision: Equatable {
        case wait
        case ready(String)
        case reject
    }

    static func decideOutput(entries: Set<String>) -> OutputDecision {
        guard !entries.isEmpty else { return .wait }
        guard entries.count == 1, let name = entries.first,
              name.hasPrefix("Finepin-"), name.hasSuffix(".png") else { return .reject }
        return .ready(name)
    }

    static func isCompletePNG(_ data: Data) -> Bool {
        data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
    }

    static func canFinalizeIsolation(rootEntries: Set<String>, desktopEntries: Set<String>) -> Bool {
        rootEntries == ["Desktop"] && desktopEntries.isEmpty
    }

    static func acceptsActiveProcess(preview: Bool, candidateActive: Bool,
                                     hostActive: Bool, hostIsActive: Bool) -> Bool {
        preview ? candidateActive || (hostActive && hostIsActive) : candidateActive
    }

    static func acceptsClipboardGeneration(before: Int, after: Int,
                                           expected: Data, actual: Data?) -> Bool {
        after == before + 1 && actual == expected
    }

    static func matchesOwnedFile(expectedDevice: Int64, expectedInode: UInt64, expectedData: Data,
                                 actualDevice: Int64, actualInode: UInt64, actualData: Data) -> Bool {
        expectedDevice == actualDevice && expectedInode == actualInode && expectedData == actualData
    }

    static func requireOpaque(_ surface: WindowOutputPixelSurface) throws {
        for index in stride(from: 3, to: surface.rgba.count, by: 4) where surface.rgba[index] != 255 {
            throw WindowOutputParityError.nonOpaque(index: index / 4, alpha: surface.rgba[index])
        }
    }

    static func compare(_ surfaces: [WindowOutputPixelSurface]) throws {
        guard surfaces.count >= 2 else { throw WindowOutputParityError.insufficientOutputs }
        let first = surfaces[0]
        try requireOpaque(first)
        for surface in surfaces.dropFirst() {
            try requireOpaque(surface)
            guard surface.width == first.width, surface.height == first.height else {
                throw WindowOutputParityError.dimensionsMismatch(
                    expected: "\(first.width)x\(first.height)", actual: "\(surface.width)x\(surface.height)")
            }
            for index in first.rgba.indices where first.rgba[index] != surface.rgba[index] {
                let expected = String(first.rgba[index])
                let actual = String(surface.rgba[index])
                throw WindowOutputParityError.pixelMismatch(index: index / 4, expected: expected, actual: actual)
            }
        }
    }
}
