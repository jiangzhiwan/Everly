import Foundation

@main
@MainActor
struct DisplayPreferencesCheck {
    private enum Failure: Error { case expectation(String) }

    static func main() throws {
        let domain = "Everly.DisplayPreferencesCheck.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: domain) else { throw Failure.expectation("Cannot open isolated defaults") }
        defer { defaults.removePersistentDomain(forName: domain) }
        let initial = DisplaySettingsViewModel(store: DefaultsDisplayPreferencesStore(defaults: defaults))
        try check(initial.preferences == DisplayPreferences(), "Unexpected defaults")
        initial.set(\.appearance, to: .dark)
        initial.set(\.chatTextSize, to: .large)
        initial.set(\.chatBackground, to: .plain)
        initial.set(\.language, to: .traditionalChinese)

        let reopened = DisplaySettingsViewModel(store: DefaultsDisplayPreferencesStore(defaults: defaults))
        try check(reopened.preferences == DisplayPreferences(
            appearance: .dark, chatTextSize: .large, chatBackground: .plain, language: .traditionalChinese
        ), "A saved choice was lost on reload")
        try check(AppLocalization.preferredLanguageCode(defaults: defaults) == "zh-Hant",
                  "Localization does not read the saved language")
        reopened.set(\.language, to: .system)
        try check(AppLocalization.preferredLanguageCode(defaults: defaults) == nil
                  && reopened.preferences.appearance == .dark, "Following the system changed another preference")
        defaults.set("unknown-locale", forKey: InterfaceLanguage.preferenceKey)
        let unknown = DefaultsDisplayPreferencesStore(defaults: defaults).read()
        try check(unknown.language == .system && AppLocalization.preferredLanguageCode(defaults: defaults) == nil,
                  "An unsupported override did not fall back safely")
        print("Display preferences: local persistence, independent changes, language lookup and fallback passed.")
    }

    private static func check(_ condition: Bool, _ issue: String) throws {
        guard condition else { throw Failure.expectation(issue) }
    }
}
