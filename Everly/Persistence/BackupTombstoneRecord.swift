import Foundation
import SwiftData

@Model
final class BackupTombstoneRecord {
    @Attribute(.unique) var id: String
    var table: String
    var recordID: String
    var deletedAt: Date
    var version: Int

    init(_ tombstone: BackupTombstone) {
        id = tombstone.key
        table = tombstone.table.rawValue
        recordID = tombstone.recordID
        deletedAt = tombstone.deletedAt
        version = tombstone.version
    }

    func value() throws -> BackupTombstone {
        guard version == 1, let table = BackupTombstone.Table(rawValue: table) else {
            throw EverlyError.persistenceFailed
        }
        let value = BackupTombstone(table: table, recordID: recordID, deletedAt: deletedAt)
        guard value.key == id else { throw EverlyError.persistenceFailed }
        return value
    }
}

extension ModelContext {
    /// Stages business deletion evidence in the caller's existing transaction.
    /// Sidecar records with the same timestamp as their owner use the owner's
    /// deletion boundary or their own timestamped tombstone.
    @MainActor
    func deleteTracked<Row: PersistentModel>(_ row: Row) {
        if let tombstone = backupDeletionEvidence(for: row) {
            insert(BackupTombstoneRecord(tombstone))
        }
        delete(row)
    }

    private func backupDeletionEvidence<Row: PersistentModel>(for row: Row) -> BackupTombstone? {
        let table: BackupTombstone.Table
        let id: String
        switch row {
        case let record as CharacterRecord: (table, id) = (.characters, record.id)
        case let record as ConversationRecord: (table, id) = (.conversations, record.id)
        case let record as MessageRecord: (table, id) = (.messages, record.id)
        case let record as AttachmentRecord: (table, id) = (.attachments, record.id)
        case let record as DocumentAttachmentRecord: (table, id) = (.documents, record.id)
        case let record as ConversationDigestRecord: (table, id) = (.digests, record.id)
        case let record as GroupMessageAudienceRecord: (table, id) = (.audiences, record.id)
        case let record as ChatEventRecord: (table, id) = (.chatEvents, record.id)
        case let record as ChatExcerptRecord: (table, id) = (.excerpts, record.id)
        case let record as RelationshipRecord: (table, id) = (.relationshipIndicators, record.id)
        case let record as RelationshipGroupRecord: (table, id) = (.groups, record.id)
        case let record as ConfirmedRelationshipRecord: (table, id) = (.confirmedRelationships, record.characterID)
        case let record as RelationshipProposalRecord: (table, id) = (.proposals, record.id.uuidString)
        case let record as RelationshipEventRecord: (table, id) = (.relationshipEvents, record.id.uuidString)
        case let record as RelationshipGrowthRecord: (table, id) = (.growth, record.messageID)
        case let record as MemoryRecord: (table, id) = (.memories, record.id)
        case let record as MemoryProvenanceRecord: (table, id) = (.memorySources, record.memoryID)
        case let record as CharacterEmotionRecord: (table, id) = (.emotions, record.characterID)
        case let record as CharacterLifeEventRecord: (table, id) = (.lifeEvents, record.id)
        case let record as CharacterSocialBondRecord: (table, id) = (.socialBonds, record.id)
        case let record as CharacterSocialEventRecord: (table, id) = (.socialEvents, record.id)
        case let record as ResourceUsageTallyRecord: (table, id) = (.resourceUsage, record.id)
        case let record as LocalWorkRecord: (table, id) = (.workReceipts, record.id)
        case let record as MomentRecord: (table, id) = (.moments, record.id)
        case let record as MomentCommentRecord: (table, id) = (.comments, record.id)
        case let record as MomentReactionRecord: (table, id) = (.reactions, record.id)
        case let record as KeepsakeReferenceRecord: (table, id) = (.keepsakes, record.id)
        case let record as UserProfileRecord: (table, id) = (.profile, record.id)
        case let record as AppSettingsRecord: (table, id) = (.appSettings, record.id)
        case let record as ModelConfigurationRecord: (table, id) = (.modelServices, record.capabilityRawValue)
        default: return nil
        }
        return BackupTombstone(table: table, recordID: id, deletedAt: .now)
    }
}
