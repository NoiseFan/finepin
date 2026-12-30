import Foundation

enum ScreenshotFile {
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
