import Foundation
import Testing
@testable import FinepinCore

struct ScreenshotFileTests {
    @Test func simultaneousSavesNeverReplaceAnExistingFileOrEachOther() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let time = Date()
        let original = folder.appendingPathComponent(ScreenshotFile.filename(at: time))
        try Data([0]).write(to: original)
        let written = try await withThrowingTaskGroup(of: URL.self) { group in
            for byte in UInt8(1)...8 {
                group.addTask {
                    try ScreenshotFile.saveNewPNG(Data([byte]), in: folder, at: time)
                }
            }
            var results = Set<URL>()
            for try await url in group { results.insert(url) }
            return results
        }
        #expect(written.count == 8)
        #expect(written.allSatisfy { $0.pathExtension == "png" })
        #expect(try Data(contentsOf: original) == Data([0]))
        let bytes = try written.map { try Data(contentsOf: $0) }
        #expect(Set(bytes) == Set((UInt8(1)...8).map { Data([$0]) }))
    }

    @Test func savingToAFileInsteadOfADirectoryFailsWithoutChangingIt() throws {
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([0]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(throws: Error.self) { try ScreenshotFile.saveNewPNG(Data([1]), in: file) }
        #expect(try Data(contentsOf: file) == Data([0]))
    }
}
