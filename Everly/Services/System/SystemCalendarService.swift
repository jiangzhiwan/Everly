import EventKit
import Foundation

/// Reads only bounded upcoming event titles and times after full calendar authorization.
@MainActor
final class SystemCalendarService: CalendarServicing {
    private enum Limits {
        static let lookAheadDays = 7
        static let maximumEvents = 10
        static let maximumTitleCharacters = 200
    }

    private let eventStore: EKEventStore
    private let calendar: Calendar

    init(eventStore: EKEventStore = EKEventStore(), calendar: Calendar = .autoupdatingCurrent) {
        self.eventStore = eventStore
        self.calendar = calendar
    }

    var authorizationStatus: LifeDataAuthorizationStatus {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .notDetermined:
            .notDetermined
        case .restricted:
            .restricted
        case .denied, .writeOnly:
            .denied
        case .fullAccess:
            .authorized
        @unknown default:
            .unavailable
        }
    }

    func requestAuthorization() async -> LifeDataAuthorizationStatus {
        guard authorizationStatus == .notDetermined else { return authorizationStatus }
        do {
            let granted = try await eventStore.requestFullAccessToEvents()
            return granted ? .authorized : authorizationStatus
        } catch {
            return authorizationStatus == .notDetermined ? .unavailable : authorizationStatus
        }
    }

    func upcomingEvents(referenceDate: Date) async throws -> [CalendarEventSummary] {
        guard authorizationStatus == .authorized else {
            throw permissionError(for: authorizationStatus)
        }
        guard let endDate = calendar.date(byAdding: .day, value: Limits.lookAheadDays, to: referenceDate) else {
            throw LifeDataError.unavailable
        }
        let predicate = eventStore.predicateForEvents(
            withStart: referenceDate,
            end: endDate,
            calendars: nil
        )
        return eventStore.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }
            .prefix(Limits.maximumEvents)
            .map { event in
                CalendarEventSummary(
                    title: normalizedTitle(event.title),
                    startDate: event.startDate,
                    endDate: max(event.startDate, event.endDate)
                )
            }
    }

    private func normalizedTitle(_ value: String?) -> String {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = trimmed.isEmpty ? AppLocalization.string("未命名日程") : trimmed
        return String(title.prefix(Limits.maximumTitleCharacters))
    }

    private func permissionError(for status: LifeDataAuthorizationStatus) -> LifeDataError {
        switch status {
        case .denied:
            .permissionDenied
        case .restricted:
            .permissionRestricted
        case .notDetermined, .authorized, .unavailable:
            .unavailable
        }
    }
}
