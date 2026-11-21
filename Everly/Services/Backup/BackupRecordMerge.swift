import Foundation

/// Versioned deletion evidence travels with the business snapshot and is
/// compared against the same stable ID and timestamp as the live record.
struct BackupTombstone: Equatable, Codable, Sendable {
    enum Table: String, Codable, CaseIterable, Sendable {
        case characters, conversations, messages, attachments, documents, digests, audiences
        case chatEvents, excerpts, relationshipIndicators, groups, confirmedRelationships
        case proposals, relationshipEvents, growth, memories, memorySources
        case emotions, lifeEvents, socialBonds, socialEvents, resourceUsage, workReceipts
        case moments, comments, reactions, keepsakes, profile, appSettings, modelServices
    }

    let table: Table
    let recordID: String
    let deletedAt: Date
    let version: Int

    init(table: Table, recordID: String, deletedAt: Date) {
        self.table = table
        self.recordID = recordID
        self.deletedAt = deletedAt
        version = 1
    }

    var key: String { "\(table.rawValue):\(recordID)" }
}

struct BackupMergeReport: Equatable, Sendable {
    enum Reason: Hashable, Sendable {
        case simultaneousEdits
        case invalidClock
        case lockedCharacter
        case conflictingIdentity
    }

    var inserted = 0
    var updated = 0
    var deleted = 0
    var skipped: [Reason: Int] = [:]
}

struct BackupRecordMerge {
    enum Failure: Error, Equatable {
        case invalidStableID
        case duplicateStableID
        case invalidTombstone
        case invalidArchiveDate
        case lockedCharacterConflict
        case conflictingRecordIdentity
    }

    struct Result<Row> {
        let final: [Row]
        let upserts: [Row]
        let deletions: Set<String>
    }

    /// Five minutes allows ordinary clock skew while reporting implausible
    /// future writes. Use the earlier timestamp as the reference.
    static let clockTolerance: TimeInterval = 300
    private let cutoff: Date
    private let localCutoff: Date
    private let localTombstones: [String: BackupTombstone]
    private let incomingTombstones: [String: BackupTombstone]
    private let encoder: JSONEncoder
    private(set) var tombstonesToSave: [BackupTombstone] = []
    private(set) var report = BackupMergeReport()

    init(createdAt: Date, restoredAt: Date, local: [BackupTombstone], incoming: [BackupTombstone]) throws {
        guard createdAt.timeIntervalSinceReferenceDate.isFinite, restoredAt.timeIntervalSinceReferenceDate.isFinite,
              createdAt <= restoredAt.addingTimeInterval(Self.clockTolerance) else {
            throw Failure.invalidArchiveDate
        }
        cutoff = min(createdAt, restoredAt).addingTimeInterval(Self.clockTolerance)
        localCutoff = restoredAt.addingTimeInterval(Self.clockTolerance)
        localTombstones = try Self.index(local, id: \.key)
        incomingTombstones = try Self.index(incoming, id: \.key)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        self.encoder = encoder
        guard (local + incoming).allSatisfy({
            $0.version == 1 && Self.validID($0.recordID) && $0.deletedAt.timeIntervalSinceReferenceDate.isFinite
        }) else {
            throw Failure.invalidTombstone
        }
    }

    mutating func select<Row: Encodable>(
        _ table: BackupTombstone.Table,
        local: [Row],
        incoming: [Row],
        id: (Row) -> String,
        created: ((Row) -> Date)? = nil,
        updated: (Row) -> Date,
        conflict: (Row, Row) -> BackupMergeReport.Reason? = { _, _ in nil }
    ) throws -> Result<Row> {
        var final = try Self.index(local, id: id)
        let remote = try Self.index(incoming, id: id)
        var upserts: [Row] = []
        var deletions: Set<String> = []
        let deletedIDs = incomingTombstones.values.filter { $0.table == table }.map(\.recordID)
        for recordID in Set(remote.keys).union(deletedIDs).sorted() {
            let key = "\(table.rawValue):\(recordID)"
            let localRecord = final[recordID]
            var incomingRecord = remote[recordID]
            let localDelete = localTombstones[key]
            var remoteDelete = incomingTombstones[key]
            if let proposed = remoteDelete, proposed.deletedAt > cutoff {
                report.skipped[.invalidClock, default: 0] += 1
                remoteDelete = nil
            }
            if let row = localRecord, !validRevision(updated(row), created: created?(row), through: localCutoff) {
                report.skipped[.invalidClock, default: 0] += 1
                continue
            }
            if let row = incomingRecord, !validRevision(updated(row), created: created?(row), through: cutoff) {
                report.skipped[.invalidClock, default: 0] += 1
                incomingRecord = nil
            }
            if let candidate = incomingRecord, let current = localRecord, let reason = conflict(current, candidate) {
                report.skipped[reason, default: 0] += 1
                continue
            }
            let newestDeletion = [localDelete, remoteDelete].compactMap { $0 }.max { $0.deletedAt < $1.deletedAt }
            if let remoteDelete, remoteDelete == newestDeletion, remoteDelete != localDelete {
                tombstonesToSave.append(remoteDelete)
            }
            if let deletion = newestDeletion,
               let row = localRecord, deletion.deletedAt >= updated(row),
               incomingRecord.map({ updated($0) > deletion.deletedAt }) != true {
                deletions.insert(recordID)
                final.removeValue(forKey: recordID)
                report.deleted += 1
                continue
            }
            guard let candidate = incomingRecord else { continue }
            let revision = updated(candidate)
            if let newestDeletion, newestDeletion.deletedAt >= revision { continue }
            if let current = localRecord {
                let previous = updated(current)
                if previous == revision {
                    if try encoder.encode(current) != encoder.encode(candidate) {
                        report.skipped[.simultaneousEdits, default: 0] += 1
                    }
                    continue
                }
                guard previous < revision else { continue }
                report.updated += 1
            } else {
                report.inserted += 1
            }
            final[recordID] = candidate
            upserts.append(candidate)
        }
        return Result(final: final.keys.sorted().compactMap { final[$0] }, upserts: upserts, deletions: deletions)
    }

    private func validRevision(_ updated: Date, created: Date?, through cutoff: Date) -> Bool {
        let start = created ?? updated
        return updated.timeIntervalSinceReferenceDate.isFinite && start.timeIntervalSinceReferenceDate.isFinite
            && updated >= start && updated <= cutoff
    }

    static func index<Row>(_ values: [Row], id: (Row) -> String) throws -> [String: Row] {
        var result: [String: Row] = [:]
        for row in values {
            let key = id(row)
            guard validID(key) else { throw Failure.invalidStableID }
            guard result.updateValue(row, forKey: key) == nil else { throw Failure.duplicateStableID }
        }
        return result
    }

    private static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 2_048
            && value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}
