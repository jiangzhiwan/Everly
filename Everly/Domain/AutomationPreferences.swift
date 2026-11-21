import Foundation

struct AutomationPreferences: Equatable, Codable, Sendable {
    static let foregroundLimits = 1...3
    static let dailyLimits = 1...6

    struct DailyWindow: Equatable, Codable, Sendable {
        static let hours = 0..<24
        var isEnabled = false
        var startHour: Int
        var endHour: Int

        // Matching endpoints represent the full day. All other windows have
        // an inclusive start and an exclusive end, including across midnight.
        func contains(_ hour: Int) -> Bool {
            guard Self.hours.contains(startHour), Self.hours.contains(endHour), Self.hours.contains(hour) else {
                return false
            }
            if startHour == endHour { return true }
            if startHour < endHour { return hour >= startHour && hour < endHour }
            return hour >= startHour || hour < endHour
        }
    }

    var isPaused = false
    var proactiveMessagesEnabled = true
    var automaticMomentsEnabled = true
    var lifeEventsEnabled = false
    var autonomousSocialEnabled = false
    var autonomousSocialActivitiesEnabled = false
    var autonomousSocialCharacterIDs: Set<String> = []
    var maximumForegroundStarts = Self.foregroundLimits.upperBound
    var maximumDailyStarts = Self.dailyLimits.upperBound
    var allowedHours = DailyWindow(startHour: 9, endHour: 21)
    var quietHours = DailyWindow(startHour: 22, endHour: 7)

    func allowsWork(at date: Date, calendar: Calendar) -> Bool {
        guard !isPaused else { return false }
        let hour = calendar.component(.hour, from: date)
        return (!allowedHours.isEnabled || allowedHours.contains(hour))
            && (!quietHours.isEnabled || !quietHours.contains(hour))
    }
}

enum ForegroundAutomationAllowance {
    private static let mediumAbsence: TimeInterval = 3_600
    private static let longAbsence: TimeInterval = 8 * 3_600

    static func maximumStarts(lastInactiveAt: Date?, activatedAt: Date) -> Int {
        guard let lastInactiveAt else { return AutomationPreferences.foregroundLimits.upperBound }
        let absence = activatedAt.timeIntervalSince(lastInactiveAt)
        if absence >= longAbsence { return 3 }
        if absence >= mediumAbsence { return 2 }
        return 1
    }

    static func shouldSupplementLife(lastInactiveAt: Date?, activatedAt: Date) -> Bool {
        guard let lastInactiveAt else { return false }
        return activatedAt.timeIntervalSince(lastInactiveAt) >= mediumAbsence
    }
}
