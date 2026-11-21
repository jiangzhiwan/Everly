import Foundation
import XCTest
@testable import Everly

@MainActor
final class AutomationPreferencesTests: XCTestCase {
    func testAbsenceLimitsSurviveStoreReopenAndConsumeFirstInactiveDateOnce() throws {
        let suite = "EverlyAutomationAbsenceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DefaultsAutomationPreferencesStore(defaults: defaults)
        let start = Date(timeIntervalSince1970: 100_000)
        store.markInactive(at: start)
        store.markInactive(at: start.addingTimeInterval(50))

        let reopened = DefaultsAutomationPreferencesStore(defaults: defaults)
        let inactiveAt = reopened.takeLastInactiveDate()
        XCTAssertEqual(inactiveAt, start)
        XCTAssertNil(store.takeLastInactiveDate())
        for (seconds, limit) in [(-1.0, 1), (3_599.0, 1), (3_600.0, 2), (28_799.0, 2), (28_800.0, 3), (999_999.0, 3)] {
            XCTAssertEqual(ForegroundAutomationAllowance.maximumStarts(
                lastInactiveAt: inactiveAt, activatedAt: start.addingTimeInterval(seconds)
            ), limit)
        }
    }

    func testAllowedHoursAndQuietHoursAcrossMidnight() throws {
        let calendar = try localCalendar()
        var preferences = AutomationPreferences()
        preferences.allowedHours = .init(isEnabled: true, startHour: 20, endHour: 8)
        preferences.quietHours = .init(isEnabled: true, startHour: 23, endHour: 6)

        for (hour, expected) in [(19, false), (20, true), (23, false), (0, false), (6, true), (8, false)] {
            let date = try date(atHour: hour, calendar: calendar)
            XCTAssertEqual(preferences.allowsWork(at: date, calendar: calendar), expected, "Local hour \(hour)")
        }
        preferences.quietHours.startHour = preferences.quietHours.endHour
        let morning = try date(atHour: 7, calendar: calendar)
        XCTAssertFalse(preferences.allowsWork(at: morning, calendar: calendar))
    }

    func testSettingsPersistAndBlockedWorkDoesNotConsumeUsage() throws {
        let suite = "EverlyAutomationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DefaultsAutomationPreferencesStore(defaults: defaults)
        let viewModel = AutomationSettingsViewModel(store: store)
        viewModel.preferences.proactiveMessagesEnabled = false
        viewModel.preferences.maximumDailyStarts = 1
        viewModel.preferences.quietHours = .init(isEnabled: true, startHour: 22, endHour: 8)
        XCTAssertEqual(DefaultsAutomationPreferencesStore(defaults: defaults).read(), viewModel.preferences)

        let calendar = try localCalendar()
        var time = try date(atHour: 7, calendar: calendar)
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        let repository = SwiftDataResourceUsageRepository(context: container.mainContext)
        let budget = AutomationBudget(repository: repository, now: { time }, preferences: store, calendar: { calendar })
        let passID = budget.beginForegroundPass()
        XCTAssertNil(budget.acquire(for: .momentPost, passID: passID))
        XCTAssertEqual(try repository.usage(dayKey: "2026-11-21").count, 0)

        time = try date(atHour: 8, calendar: calendar)
        XCTAssertNil(budget.acquire(for: .proactiveMessage, passID: passID))
        let permit = try XCTUnwrap(budget.acquire(for: .momentPost, passID: passID))
        budget.release(permit)
        XCTAssertNil(budget.acquire(for: .momentPost, passID: passID))
        viewModel.preferences.isPaused = true
        XCTAssertNil(budget.acquire(for: .momentInteraction, passID: nil))
        XCTAssertEqual(try repository.usage(dayKey: "2026-11-21").first?.requestCount, 1)
    }

    private func localCalendar() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        return calendar
    }

    private func date(atHour hour: Int, calendar: Calendar) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 21, hour: hour)))
    }
}
