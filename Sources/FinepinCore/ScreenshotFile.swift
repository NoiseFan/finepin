import Foundation

enum ScreenshotFile {
    /// ImageIO can add eXIf even when the input was a fresh RGBA bitmap.
    /// Retain only the raster and its color interpretation. PNG chunk checksums
    /// cover each chunk independently, so kept chunks remain byte-for-byte intact.
    static func rasterOnlyPNG(_ encoded: Data) -> Data? {
        let signature = Data([137, 80, 78, 71, 13, 10, 26, 10])
        guard encoded.starts(with: signature) else { return nil }
        var result = signature
        var offset = encoded.startIndex + signature.count
        var hasPixels = false
        while encoded.endIndex - offset >= 12 {
            let length = encoded[offset..<(offset + 4)].reduce(0) { $0 * 256 + Int($1) }
            let next = offset + 12 + length
            guard next <= encoded.endIndex else { return nil }
            let type = String(decoding: encoded[(offset + 4)..<(offset + 8)], as: UTF8.self)
            if offset == encoded.startIndex + signature.count, type != "IHDR" { return nil }
            switch type {
            case "IDAT": hasPixels = true
            case "IHDR", "sRGB", "gAMA", "cHRM", "PLTE", "tRNS": break
            case "IEND":
                guard hasPixels, length == 0, next == encoded.endIndex else { return nil }
                result.append(encoded[offset..<next])
                return result
            default:
                offset = next
                continue
            }
            result.append(encoded[offset..<next])
            offset = next
        }
        return nil
    }

    static func filename(at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "Finepin-\(formatter.string(from: date)).png"
    }

    /// Reserve each name as part of the write. Never replace a file that arrives
    /// between checking a name and saving another capture in the same second.
    @discardableResult
    static func saveNewPNG(_ data: Data, in directory: URL,
                           at date: Date = Date()) throws -> URL {
        let first = directory.appendingPathComponent(filename(at: date))
        let stem = first.deletingPathExtension().lastPathComponent
        for index in 1...100 {
            let url = index == 1 ? first : directory.appendingPathComponent("\(stem)-\(index).png")
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
