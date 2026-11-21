import Foundation
import SwiftData

/// Persists only execution metadata. Prompts, media and credentials are kept out of the ledger.
@Model
final class LocalWorkRecord {
    @Attribute(.unique) var id: String
    var kind: String
    var scopeID: String
    var dueAt: Date
    var status: String
    var attemptCount: Int
    var availableAt: Date
    var token: UUID?
    var createdAt: Date
    var updatedAt: Date

    init(occurrence: LocalWorkOccurrence, date: Date) {
        id = occurrence.id
        kind = occurrence.kind.rawValue
        scopeID = occurrence.scopeID
        dueAt = occurrence.dueAt
        status = LocalWorkStatus.waiting.rawValue
        attemptCount = 0
        availableAt = occurrence.dueAt
        createdAt = date
        updatedAt = date
    }
}

extension LocalWorkRecord {
    convenience init(backup: BackupBusinessSnapshot.WorkReceipt) {
        self.init(occurrence: .init(kind: backup.kind, scopeID: backup.scopeID, dueAt: backup.dueAt), date: backup.createdAt)
        status = backup.status.rawValue
        attemptCount = backup.attemptCount
        availableAt = backup.availableAt
        updatedAt = backup.updatedAt
    }
}
