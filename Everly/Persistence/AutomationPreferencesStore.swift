import Foundation

@MainActor
protocol AutomationPreferencesStoring {
    func read() -> AutomationPreferences
    func save(_ preferences: AutomationPreferences)
    func markInactive(at date: Date)
    func takeLastInactiveDate() -> Date?
}

struct DefaultsAutomationPreferencesStore: AutomationPreferencesStoring {
    private let defaults: UserDefaults
    private static let key = "Everly.Automation.Preferences"
    private static let inactiveDateKey = "Everly.Automation.InactiveDate"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func read() -> AutomationPreferences {
        var preferences = AutomationPreferences()
        guard let stored = defaults.dictionary(forKey: Self.key) else { return preferences }
        preferences.isPaused = stored["paused"] as? Bool ?? preferences.isPaused
        preferences.proactiveMessagesEnabled = stored["proactive"] as? Bool ?? preferences.proactiveMessagesEnabled
        preferences.automaticMomentsEnabled = stored["moments"] as? Bool ?? preferences.automaticMomentsEnabled
        preferences.lifeEventsEnabled = stored["lifeEvents"] as? Bool ?? preferences.lifeEventsEnabled
        preferences.autonomousSocialEnabled = stored["socialEnabled"] as? Bool ?? preferences.autonomousSocialEnabled
        preferences.autonomousSocialActivitiesEnabled = stored["socialActivitiesEnabled"] as? Bool
            ?? preferences.autonomousSocialActivitiesEnabled
        preferences.autonomousSocialCharacterIDs = Set(stored["socialCharacters"] as? [String] ?? [])
        if let limit = stored["foregroundLimit"] as? Int, AutomationPreferences.foregroundLimits.contains(limit) {
            preferences.maximumForegroundStarts = limit
        }
        if let limit = stored["dailyLimit"] as? Int, AutomationPreferences.dailyLimits.contains(limit) {
            preferences.maximumDailyStarts = limit
        }
        preferences.allowedHours = window(in: stored, key: "allowedHours", fallback: preferences.allowedHours)
        preferences.quietHours = window(in: stored, key: "quietHours", fallback: preferences.quietHours)
        return preferences
    }

    func save(_ preferences: AutomationPreferences) {
        defaults.set([
            "paused": preferences.isPaused,
            "proactive": preferences.proactiveMessagesEnabled,
            "moments": preferences.automaticMomentsEnabled,
            "lifeEvents": preferences.lifeEventsEnabled,
            "socialEnabled": preferences.autonomousSocialEnabled,
            "socialActivitiesEnabled": preferences.autonomousSocialActivitiesEnabled,
            "socialCharacters": preferences.autonomousSocialCharacterIDs.sorted(),
            "foregroundLimit": preferences.maximumForegroundStarts,
            "dailyLimit": preferences.maximumDailyStarts,
            "allowedHours": encoded(preferences.allowedHours),
            "quietHours": encoded(preferences.quietHours)
        ], forKey: Self.key)
    }

    func markInactive(at date: Date) {
        guard defaults.object(forKey: Self.inactiveDateKey) == nil else { return }
        defaults.set(date, forKey: Self.inactiveDateKey)
    }

    func takeLastInactiveDate() -> Date? {
        let date = defaults.object(forKey: Self.inactiveDateKey) as? Date
        defaults.removeObject(forKey: Self.inactiveDateKey)
        return date
    }

    private func window(
        in stored: [String: Any], key: String, fallback: AutomationPreferences.DailyWindow
    ) -> AutomationPreferences.DailyWindow {
        guard let fields = stored[key] as? [String: Any],
              let enabled = fields["enabled"] as? Bool,
              let start = fields["start"] as? Int, let end = fields["end"] as? Int,
              AutomationPreferences.DailyWindow.hours.contains(start),
              AutomationPreferences.DailyWindow.hours.contains(end) else { return fallback }
        return .init(isEnabled: enabled, startHour: start, endHour: end)
    }

    private func encoded(_ window: AutomationPreferences.DailyWindow) -> [String: Any] {
        ["enabled": window.isEnabled, "start": window.startHour, "end": window.endHour]
    }
}

final class TransientAutomationPreferencesStore: AutomationPreferencesStoring {
    private var preferences = AutomationPreferences()
    private var inactiveDate: Date?

    func read() -> AutomationPreferences { preferences }
    func save(_ preferences: AutomationPreferences) { self.preferences = preferences }

    func markInactive(at date: Date) {
        if inactiveDate == nil { inactiveDate = date }
    }

    func takeLastInactiveDate() -> Date? {
        defer { inactiveDate = nil }
        return inactiveDate
    }
}
