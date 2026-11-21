import Foundation

@MainActor
protocol DisplayPreferencesStoring {
    func read() -> DisplayPreferences
    func save(_ preferences: DisplayPreferences)
}

struct DefaultsDisplayPreferencesStore: DisplayPreferencesStoring {
    private let defaults: UserDefaults

    private enum Key {
        static let appearance = "Everly.Display.Appearance"
        static let chatTextSize = "Everly.Display.ChatTextSize"
        static let chatBackground = "Everly.Display.ChatBackground"
    }

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func read() -> DisplayPreferences {
        DisplayPreferences(
            appearance: defaults.string(forKey: Key.appearance).flatMap(DisplayPreferences.Appearance.init(rawValue:)) ?? .system,
            chatTextSize: defaults.string(forKey: Key.chatTextSize).flatMap(DisplayPreferences.ChatTextSize.init(rawValue:)) ?? .standard,
            chatBackground: defaults.string(forKey: Key.chatBackground).flatMap(DisplayPreferences.ChatBackground.init(rawValue:)) ?? .artwork,
            language: defaults.string(forKey: InterfaceLanguage.preferenceKey).flatMap(InterfaceLanguage.init(rawValue:)) ?? .system
        )
    }

    func save(_ preferences: DisplayPreferences) {
        defaults.set(preferences.appearance.rawValue, forKey: Key.appearance)
        defaults.set(preferences.chatTextSize.rawValue, forKey: Key.chatTextSize)
        defaults.set(preferences.chatBackground.rawValue, forKey: Key.chatBackground)
        if preferences.language == .system {
            defaults.removeObject(forKey: InterfaceLanguage.preferenceKey)
        } else {
            defaults.set(preferences.language.rawValue, forKey: InterfaceLanguage.preferenceKey)
        }
    }
}

final class TransientDisplayPreferencesStore: DisplayPreferencesStoring {
    private var preferences = DisplayPreferences()
    func read() -> DisplayPreferences { preferences }
    func save(_ preferences: DisplayPreferences) { self.preferences = preferences }
}
