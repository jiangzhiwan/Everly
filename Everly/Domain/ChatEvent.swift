import Foundation

/// A user-authored event shared only in the owning conversation. The source
/// message holds the title and owns all of the event's media.
struct ChatEvent: Hashable, Codable, Sendable {
    enum Kind: String, CaseIterable, Codable, Identifiable, Sendable {
        case birthday, anniversary, invitation, date, trip

        var id: Self { self }
    }

    static let maximumTitleLength = 200
    static let dataVersion = 1

    let kind: Kind
    /// Gregorian civil day encoded as UTC midnight, independent of later time-zone changes.
    let day: Date

    init(kind: Kind, selectedDate: Date, calendar: Calendar = .autoupdatingCurrent) {
        var civilCalendar = Calendar(identifier: .gregorian)
        civilCalendar.timeZone = calendar.timeZone
        let fields = civilCalendar.dateComponents([.year, .month, .day], from: selectedDate)
        self.kind = kind
        day = Self.utcCalendar.date(from: fields) ?? selectedDate
    }

    init?(kind: Kind, storedDay: Date) {
        guard storedDay.timeIntervalSinceReferenceDate.isFinite,
              Self.utcCalendar.startOfDay(for: storedDay) == storedDay else { return nil }
        self.kind = kind
        day = storedDay
    }

    static func normalizedTitle(_ title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= maximumTitleLength ? trimmed : nil
    }

    private static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }
}
