import Foundation
import SwiftData

@Model
final class LocalPreferenceRecord {
    enum Kind: String {
        case display, automation
    }

    @Attribute(.unique) var id: String
    var payload: Data
    var updatedAt: Date

    init<Value: Encodable>(_ kind: Kind, value: Value, updatedAt: Date) throws {
        id = kind.rawValue
        payload = try JSONEncoder().encode(value)
        self.updatedAt = updatedAt
    }

    static func find(_ kind: Kind, in context: ModelContext) throws -> LocalPreferenceRecord? {
        let id = kind.rawValue
        return try context.fetch(FetchDescriptor<LocalPreferenceRecord>(predicate: #Predicate { $0.id == id })).first
    }
}

/// Existing defaults provide the initial values. SwiftData owns preferences
/// once they are edited or restored, so restore can commit them with the graph.
@MainActor
struct PersistedPreferences<Value: Codable> {
    let context: ModelContext
    let kind: LocalPreferenceRecord.Kind
    private let logger = SafeLogger(category: "LocalPreferences")

    func read(fallback: @autoclosure () -> Value) -> Value {
        do {
            if let record = try LocalPreferenceRecord.find(kind, in: context) {
                return try JSONDecoder().decode(Value.self, from: record.payload)
            }
        } catch {
            logger.error("Stored preferences could not be read.")
        }
        return fallback()
    }

    @discardableResult
    func save(_ value: Value) -> Bool {
        guard !context.hasChanges else {
            logger.error("Unable to save preferences during a pending transaction.")
            return false
        }
        do {
            context.insert(try LocalPreferenceRecord(kind, value: value, updatedAt: .now))
            try context.save()
            return true
        } catch {
            context.rollback()
            logger.error("Unable to save preferences.")
            return false
        }
    }
}

@MainActor
struct SwiftDataDisplayPreferencesStore: DisplayPreferencesStoring {
    let persisted: PersistedPreferences<DisplayPreferences>
    let fallback: any DisplayPreferencesStoring

    func read() -> DisplayPreferences {
        let value = persisted.read(fallback: fallback.read())
        // Localized non-SwiftUI strings read the legacy language preference.
        if value != fallback.read() { fallback.save(value) }
        return value
    }

    func save(_ preferences: DisplayPreferences) {
        if persisted.save(preferences) { fallback.save(preferences) }
    }
}

@MainActor
struct SwiftDataAutomationPreferencesStore: AutomationPreferencesStoring {
    let persisted: PersistedPreferences<AutomationPreferences>
    let fallback: any AutomationPreferencesStoring

    func read() -> AutomationPreferences { persisted.read(fallback: fallback.read()) }
    func save(_ preferences: AutomationPreferences) { persisted.save(preferences) }
    func markInactive(at date: Date) { fallback.markInactive(at: date) }
    func takeLastInactiveDate() -> Date? { fallback.takeLastInactiveDate() }
}
