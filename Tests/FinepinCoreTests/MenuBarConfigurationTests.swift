import XCTest
@testable import FinepinCore

final class MenuBarConfigurationTests: XCTestCase {
    func testDefaultConfigurationMatchesMenuBarContract() {
        XCTAssertEqual(
            MenuBarConfiguration.default,
            MenuBarConfiguration(
                appNameLocalizationKey: "app.name",
                quitLocalizationKey: "menu.quit",
                quitKeyEquivalent: "q"
            )
        )
    }
}
