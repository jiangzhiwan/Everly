import Foundation

enum AdultEligibility {
    static let minimumAge = 18

    /// Compare civil dates. A leap-day birthday reaches the threshold on March 1 in a non-leap year.
    static func meetsMinimumAge(birthDate: Date, on today: Date, timeZone: TimeZone) -> Bool {
        guard birthDate.timeIntervalSinceReferenceDate.isFinite,
              today.timeIntervalSinceReferenceDate.isFinite else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let birth = calendar.dateComponents([.era, .year, .month, .day], from: birthDate)
        let current = calendar.dateComponents([.era, .year, .month, .day], from: today)
        guard birth.era == 1, current.era == 1,
              let year = birth.year, let currentYear = current.year,
              let month = birth.month, let currentMonth = current.month,
              let day = birth.day, let currentDay = current.day else { return false }
        let years = currentYear - year
        if years != minimumAge { return years > minimumAge }
        return (currentMonth, currentDay) >= (month, day)
    }
}

struct AdultConfirmation: Codable, Equatable, Sendable {
    static let currentVersion = 1
    let version: Int
    let confirmedAt: Date

    init(confirmedAt: Date) {
        version = Self.currentVersion
        self.confirmedAt = confirmedAt
    }

    func isValid(on today: Date) -> Bool {
        version == Self.currentVersion && confirmedAt.timeIntervalSinceReferenceDate.isFinite && confirmedAt <= today
    }
}
