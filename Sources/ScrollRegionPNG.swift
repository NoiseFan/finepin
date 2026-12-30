import CoreGraphics
import Foundation

/// Encoding and bulk I/O are cancellable from the overlay. Only the final
/// same-directory, exclusive rename is serialized with Escape on the main actor.
enum ScrollRegionPNG: Sendable {
    case copy(Data)
    case file(URL)

    static func encode(_ image: CGImage, savingIn directory: URL?) async -> Self? {
        guard !Task.isCancelled, let png = image.screenshotPNG(), !Task.isCancelled else { return nil }
        guard let directory else { return .copy(png) }
        let temporary = directory.appendingPathComponent(".Finepin-\(UUID().uuidString).tmp")
        let descriptor = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: png)
            try handle.close()
            return .file(temporary)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            return nil
        }
    }

    func discard() {
        if case .file(let url) = self { try? FileManager.default.removeItem(at: url) }
    }

    @MainActor
    static func publish(_ temporary: URL, in directory: URL, at date: Date = Date()) -> Bool {
        let first = directory.appendingPathComponent(ScreenshotFile.filename(at: date))
        let stem = first.deletingPathExtension().lastPathComponent
        for index in 1...100 {
            let url = index == 1 ? first : directory.appendingPathComponent("\(stem)-\(index).png")
            if renamex_np(temporary.path, url.path, UInt32(RENAME_EXCL)) == 0 { return true }
            if errno != EEXIST { return false }
        }
        return false
    }
}

/// All operations are synchronous. The original items live only on this
/// stack, never in the session, a retry callback or a file.
@MainActor
protocol ScrollPNGDestination {
    associatedtype Item
    var changeCount: Int { get }
    func prepare(_ png: Data) -> Item?
    func snapshot() -> [Item]?
    func claim() -> Int
    func write(_ items: [Item]) -> Bool
}

enum ScrollCopyResult { case delivered, failed, restoreFailed }

extension ScrollPNGDestination {
    func replace(with png: Data, whileActive active: () -> Bool) -> ScrollCopyResult {
        guard active(), !png.isEmpty, let item = prepare(png) else { return .failed }
        let before = changeCount
        // Loading a promised flavor may re-enter the run loop, lose the
        // selection, or allow a different application to take ownership.
        guard let previous = snapshot(), active(), changeCount == before else { return .failed }
        let own = claim()
        guard own != before, changeCount == own else { return .failed }
        if active(), write([item]) { return .delivered }
        // No second clear: a later writer must never be displaced by a
        // recovery attempt, including after Escape or a delayed retry.
        if !previous.isEmpty, changeCount == own, !write(previous), changeCount == own {
            return .restoreFailed
        }
        return .failed
    }
}
