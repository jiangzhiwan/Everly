import Foundation
import SwiftData

/// Serializes claims and the associated business commit on the app's shared context.
@MainActor
final class SwiftDataLocalWorkTracker: LocalWorkTracking {
    private enum Limits {
        static let maximumAttempts = 3
        static let initialBackoff: TimeInterval = 60
        static let recoveryBatch = 100
    }

    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func claim(_ occurrence: LocalWorkOccurrence, at date: Date) throws -> LocalWorkClaim {
        guard !occurrence.scopeID.isEmpty, occurrence.scopeID.utf8.count <= 256,
              occurrence.dueAt.timeIntervalSinceReferenceDate.isFinite else {
            throw LocalWorkError.invalidOccurrence
        }
        guard occurrence.dueAt <= date else { return .unavailable }

        return try write {
            let record: LocalWorkRecord
            if let existing = try find(occurrence.id) {
                record = existing
            } else {
                record = LocalWorkRecord(occurrence: occurrence, date: date)
                context.insert(record)
            }
            if record.status == LocalWorkStatus.running.rawValue { return .unavailable }
            guard record.status == LocalWorkStatus.waiting.rawValue,
                  record.attemptCount < Limits.maximumAttempts else { return .terminal }
            guard record.availableAt <= date else { return .unavailable }

            let token = UUID()
            record.status = LocalWorkStatus.running.rawValue
            record.attemptCount += 1
            record.token = token
            record.updatedAt = date
            return .acquired(LocalWorkLease(occurrence: occurrence, token: token))
        }
    }

    func interrupt(_ lease: LocalWorkLease, reason: LocalWorkInterruption, at date: Date) throws {
        try write {
            guard let record = try runningRecord(for: lease) else { return }
            switch reason {
            case .pause:
                record.status = LocalWorkStatus.waiting.rawValue
                record.attemptCount -= 1
                record.availableAt = date
            case .retry:
                reschedule(record, at: date)
            case .fail:
                record.status = LocalWorkStatus.failed.rawValue
            case .cancel:
                record.status = LocalWorkStatus.cancelled.rawValue
            }
            record.token = nil
            record.updatedAt = date
        }
    }

    /// The payload mutation and completion must both commit, or neither commits.
    func complete(_ lease: LocalWorkLease, at date: Date, staging: () throws -> Void) throws {
        try write {
            guard let record = try runningRecord(for: lease) else { throw LocalWorkError.staleLease }
            try staging()
            record.status = LocalWorkStatus.completed.rawValue
            record.token = nil
            record.updatedAt = date
        }
    }

    /// Call once on startup before launching any work, never on an already active tracker.
    func recoverInterruptedWork(at date: Date) throws {
        let running = LocalWorkStatus.running.rawValue
        while true {
            var query = FetchDescriptor<LocalWorkRecord>(predicate: #Predicate { $0.status == running })
            query.fetchLimit = Limits.recoveryBatch
            let interrupted = try context.fetch(query)
            guard !interrupted.isEmpty else { return }
            try write {
                for record in interrupted {
                    reschedule(record, at: date)
                    record.token = nil
                    record.updatedAt = date
                }
            }
        }
    }

    private func reschedule(_ record: LocalWorkRecord, at date: Date) {
        guard record.attemptCount < Limits.maximumAttempts else {
            record.status = LocalWorkStatus.failed.rawValue
            return
        }
        let delay = record.attemptCount < 2 ? Limits.initialBackoff : 2 * Limits.initialBackoff
        record.status = LocalWorkStatus.waiting.rawValue
        record.availableAt = date.addingTimeInterval(delay)
    }

    private func runningRecord(for lease: LocalWorkLease) throws -> LocalWorkRecord? {
        guard let record = try find(lease.occurrence.id),
              record.status == LocalWorkStatus.running.rawValue,
              record.token == lease.token else { return nil }
        return record
    }

    private func find(_ id: String) throws -> LocalWorkRecord? {
        var query = FetchDescriptor<LocalWorkRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }

    private func write<Value>(_ changes: () throws -> Value) throws -> Value {
        do {
            let result = try changes()
            if context.hasChanges { try context.save() }
            return result
        } catch {
            context.rollback()
            throw error
        }
    }
}
