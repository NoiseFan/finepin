import Foundation
import XCTest

final class FinepinTests: XCTestCase {
    func testLocalizedStringsContainApplicationAndQuitLabels() throws {
        let root = FileManager.default.currentDirectoryPath

        XCTAssertEqual(
            try localizedValue(for: "app.name", locale: "en"),
            "Finepin"
        )
        XCTAssertEqual(
            try localizedValue(for: "menu.quit", locale: "en"),
            "Quit Finepin"
        )
        XCTAssertEqual(
            try localizedValue(for: "menu.quit", locale: "zh-Hans"),
            "退出 Finepin"
        )

        func localizedValue(for key: String, locale: String) throws -> String {
            let path = "\(root)/Resources/\(locale).lproj/Localizable.strings"
            let contents = try String(contentsOfFile: path, encoding: .utf8)
            let prefix = "\"\(key)\" = \""
            guard let line = contents.split(whereSeparator: \.isNewline).first(where: {
                $0.hasPrefix(prefix) && $0.hasSuffix("\";")
            }) else {
                throw NSError(domain: "FinepinTests", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Missing localization key \(key) in \(locale)"
                ])
            }
            return String(line.dropFirst(prefix.count).dropLast(2))
        }
    }
}

XCTMain([
    testCase(FinepinTests.allTests)
])

extension FinepinTests {
    static let allTests = [
        ("testLocalizedStringsContainApplicationAndQuitLabels", testLocalizedStringsContainApplicationAndQuitLabels)
    ]
}
