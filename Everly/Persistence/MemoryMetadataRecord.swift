import Foundation
import SwiftData

/// Schema V9 metadata for one memory: where it came from, how important it is,
/// and the boundary it may cross. Keyed by the memory's stable ID so the base
/// MemoryRecord keeps its V8 definition and the migration stays add-a-class.
@Model
final class MemoryMetadataRecord {
    @Attribute(.unique) var memoryID: String
    var characterID: String
    var sourceRawValue: String
    var importance: Int
    var visibilityRawValue: String
    var updatedAt: Date

    init(
        memoryID: String,
        characterID: String,
        source: MemorySource,
        importance: Int,
        visibility: MemoryVisibility,
        updatedAt: Date
    ) {
        self.memoryID = memoryID
        self.characterID = characterID
        self.sourceRawValue = source.rawValue
        self.importance = min(3, max(0, importance))
        self.visibilityRawValue = visibility.rawValue
        self.updatedAt = updatedAt
    }
}

/// Schema V11 evidence for an automatically derived memory. The source
/// conversation is stored in MemoryRecord. This stores no message text.
@Model
final class MemoryProvenanceRecord {
    @Attribute(.unique) var memoryID: String
    var messageIDs: [String]
    var coveredUntil: Date?

    init(memoryID: String, evidence: ConversationMemoryProvenance) {
        self.memoryID = memoryID
        messageIDs = evidence.messageIDs
        coveredUntil = evidence.coveredUntil
    }

    @MainActor
    static func replace(memoryID: String, with evidence: ConversationMemoryProvenance?, in context: ModelContext) throws {
        var descriptor = FetchDescriptor<MemoryProvenanceRecord>(predicate: #Predicate { $0.memoryID == memoryID })
        descriptor.fetchLimit = 1
        let record = try context.fetch(descriptor).first
        switch (record, evidence) {
        case let (record?, evidence?):
            record.messageIDs = evidence.messageIDs
            record.coveredUntil = evidence.coveredUntil
        case let (nil, evidence?):
            context.insert(MemoryProvenanceRecord(memoryID: memoryID, evidence: evidence))
        case let (record?, nil):
            context.deleteTracked(record)
        case (nil, nil):
            break
        }
    }
}

/// Shared cleanup for metadata and source records in the caller's transaction.
@MainActor
enum SwiftDataMemoryMetadataCleanup {
    static func deleteMetadata(memoryIDs: Set<String>, in context: ModelContext) throws {
        guard !memoryIDs.isEmpty else { return }
        for record in try context.fetch(FetchDescriptor<MemoryMetadataRecord>())
        where memoryIDs.contains(record.memoryID) {
            context.deleteTracked(record)
        }
        for record in try context.fetch(FetchDescriptor<MemoryProvenanceRecord>())
        where memoryIDs.contains(record.memoryID) {
            context.deleteTracked(record)
        }
    }

    /// Legacy derived memories lack message-level evidence. Invalidate only
    /// those attached to an affected conversation, preserving explicit saves.
    static func deleteDerivedMemories(
        _ candidates: [MemoryRecord],
        affectedMessages: [MessageRecord],
        includesEntireConversation: Bool,
        in context: ModelContext
    ) throws {
        guard !candidates.isEmpty, includesEntireConversation || !affectedMessages.isEmpty else { return }
        let candidateIDs = Set(candidates.map(\.id))
        let userEntries = Set(try context.fetch(FetchDescriptor<MemoryMetadataRecord>())
            .filter { candidateIDs.contains($0.memoryID) && $0.sourceRawValue == MemorySource.userEntry.rawValue }
            .map(\.memoryID))
        let provenance = try context.fetch(FetchDescriptor<MemoryProvenanceRecord>())
            .reduce(into: [String: MemoryProvenanceRecord]()) { result, row in
                if candidateIDs.contains(row.memoryID) { result[row.memoryID] = row }
            }
        let messageIDs = Set(affectedMessages.map(\.id))
        let firstAffectedDate = affectedMessages.map(\.createdAt).min()
        let invalid = candidates.filter { memory in
            guard !userEntries.contains(memory.id) else { return false }
            guard !includesEntireConversation, let source = provenance[memory.id] else { return true }
            if !messageIDs.isDisjoint(with: source.messageIDs) { return true }
            if let coveredUntil = source.coveredUntil, let firstAffectedDate {
                return firstAffectedDate <= coveredUntil
            }
            return false
        }
        try deleteMetadata(memoryIDs: Set(invalid.map(\.id)), in: context)
        invalid.forEach(context.deleteTracked)
    }
}
