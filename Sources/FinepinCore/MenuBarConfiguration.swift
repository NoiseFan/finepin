public struct MenuBarConfiguration: Equatable, Sendable {
    public let appNameLocalizationKey: String
    public let quitLocalizationKey: String
    public let quitKeyEquivalent: String

    public init(
        appNameLocalizationKey: String,
        quitLocalizationKey: String,
        quitKeyEquivalent: String
    ) {
        self.appNameLocalizationKey = appNameLocalizationKey
        self.quitLocalizationKey = quitLocalizationKey
        self.quitKeyEquivalent = quitKeyEquivalent
    }

    public static let `default` = Self(
        appNameLocalizationKey: "app.name",
        quitLocalizationKey: "menu.quit",
        quitKeyEquivalent: "q"
    )
}
