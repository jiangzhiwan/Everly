import Foundation

enum ChatTimelineSeparator: Equatable {
    case day(Date)
    case time(Date)

    static func resolve(date: Date?, previous: Date?, calendar: Calendar = .autoupdatingCurrent) -> Self? {
        guard let date else { return nil }
        guard let previous, calendar.isDate(date, inSameDayAs: previous) else { return .day(date) }
        return date.timeIntervalSince(previous) >= 5 * 60 ? .time(date) : nil
    }

    var displayText: String {
        switch self {
        case .day(let date): date.formatted(date: .abbreviated, time: .omitted)
        case .time(let date): date.formatted(date: .omitted, time: .shortened)
        }
    }
}
