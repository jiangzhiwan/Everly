import Foundation
import SwiftData

@MainActor
protocol BackupSnapshotReading: AnyObject {
    func snapshot() throws -> BackupBusinessSnapshot
}

/// Reads the business allowlist in one actor turn. A backup never copies the
/// SwiftData store, arbitrary UserDefaults, or provider persistence records.
@MainActor
final class SwiftDataBackupSnapshotRepository: BackupSnapshotReading {
    private let context: ModelContext
    private let display: any DisplayPreferencesStoring
    private let automation: any AutomationPreferencesStoring

    init(context: ModelContext, display: any DisplayPreferencesStoring, automation: any AutomationPreferencesStoring) {
        self.context = context
        self.display = display
        self.automation = automation
    }

    func snapshot() throws -> BackupBusinessSnapshot {
        let roles = SwiftDataCharacterRepository(context: context)
        let characters = try roles.fetchCharacters(includeArchived: true).map { character in
            guard let lock = try roles.lock(characterID: character.id) else {
                throw EverlyError.persistenceFailed
            }
            return BackupBusinessSnapshot.Character(definition: character, lock: lock)
        }
        return try BackupBusinessSnapshot(
            characters: characters, chats: chats(), relationships: relationships(),
            activity: activity(), timeline: timeline(), settings: settings(),
            tombstones: rows(BackupTombstoneRecord.self).map { try $0.value() }
        )
    }

    private func chats() throws -> BackupBusinessSnapshot.Chats {
        try BackupBusinessSnapshot.Chats(
            conversations: rows(ConversationRecord.self).map(\.domainModel),
            messages: rows(MessageRecord.self).map(\.domainModel),
            attachments: rows(AttachmentRecord.self).map(\.domainModel),
            documents: rows(DocumentAttachmentRecord.self).map { try $0.metadata() },
            extractions: rows(DocumentExtractionRecord.self).compactMap { $0.extraction() },
            digests: rows(ConversationDigestRecord.self).map(\.domainModel),
            audiences: rows(GroupMessageAudienceRecord.self).map {
                .init(messageID: $0.id, conversationID: $0.conversationID,
                      participantIDs: $0.participantIDs, createdAt: $0.createdAt)
            },
            events: rows(ChatEventRecord.self).map {
                guard let event = $0.event else { throw EverlyError.persistenceFailed }
                return .init(messageID: $0.id, conversationID: $0.conversationID, event: event,
                             createdAt: $0.createdAt, updatedAt: $0.updatedAt)
            },
            excerpts: rows(ChatExcerptRecord.self).map {
                .init(messageID: $0.id, sourceConversationID: $0.sourceConversationID,
                      sourceMessageID: $0.sourceMessageID, sourceVersion: $0.sourceVersion, createdAt: $0.createdAt)
            }
        )
    }

    private func relationships() throws -> BackupBusinessSnapshot.Relationships {
        let memories = try SwiftDataMemoryRepository(context: context).fetchMemories(characterID: nil)
        let memoryRevisions = try BackupRecordMerge.index(memories, id: \.id)
        return try BackupBusinessSnapshot.Relationships(
            indicators: rows(RelationshipRecord.self).map(\.domainModel),
            groups: rows(RelationshipGroupRecord.self).map(\.domainModel),
            confirmed: rows(ConfirmedRelationshipRecord.self).map { try $0.value() },
            proposals: rows(RelationshipProposalRecord.self).map { try $0.value() },
            events: rows(RelationshipEventRecord.self).map { try $0.value() },
            growth: rows(RelationshipGrowthRecord.self).map {
                guard let signal = RelationshipGrowthSignal(rawValue: $0.signalRawValue) else {
                    throw EverlyError.persistenceFailed
                }
                return .init(messageID: $0.messageID, conversationID: $0.conversationID, characterID: $0.characterID,
                             signal: signal, occurredAt: $0.occurredAt)
            },
            memories: memories,
            memorySources: rows(MemoryProvenanceRecord.self).compactMap {
                guard let revision = memoryRevisions[$0.memoryID]?.updatedAt else { return nil }
                return .init(memoryID: $0.memoryID, provenance: .init(messageIDs: $0.messageIDs, coveredUntil: $0.coveredUntil),
                             updatedAt: revision)
            }
        )
    }

    private func activity() throws -> BackupBusinessSnapshot.Activity {
        try BackupBusinessSnapshot.Activity(
            emotions: rows(CharacterEmotionRecord.self).map { .init(emotion: try $0.value(), createdAt: $0.createdAt) },
            lifeEvents: rows(CharacterLifeEventRecord.self).map { try $0.value() },
            bonds: rows(CharacterSocialBondRecord.self).map { try $0.value() },
            socialEvents: rows(CharacterSocialEventRecord.self).map { try $0.value() },
            resourceUsage: rows(ResourceUsageTallyRecord.self).map { try $0.value() },
            workReceipts: rows(LocalWorkRecord.self).compactMap {
                guard let status = LocalWorkStatus(rawValue: $0.status),
                      let kind = LocalWorkOccurrence.Kind(rawValue: $0.kind) else {
                    throw EverlyError.persistenceFailed
                }
                switch status {
                case .completed, .failed, .cancelled:
                    return .init(id: $0.id, kind: kind, scopeID: $0.scopeID, dueAt: $0.dueAt,
                                 status: status, attemptCount: $0.attemptCount, availableAt: $0.availableAt,
                                 createdAt: $0.createdAt, updatedAt: $0.updatedAt)
                case .waiting, .running:
                    return nil
                }
            }
        )
    }

    private func timeline() throws -> BackupBusinessSnapshot.Timeline {
        try BackupBusinessSnapshot.Timeline(
            moments: SwiftDataMomentRepository(context: context).fetchMoments(),
            comments: rows(MomentCommentRecord.self).map(\.domainModel),
            reactions: rows(MomentReactionRecord.self).map(\.domainModel),
            keepsakes: rows(KeepsakeReferenceRecord.self).map { try $0.value() }
        )
    }

    private func settings() throws -> BackupBusinessSnapshot.Settings {
        let modelServices = try SwiftDataModelConfigurationRepository(context: context).fetchConfigurations()
            .map(BackupBusinessSnapshot.ModelService.init)
        var app = try rows(AppSettingsRecord.self).first { $0.id == EverlyAppSettings.singletonID }?.domainModel
        app?.locationEnabled = false
        app?.weatherEnabled = false
        app?.calendarEnabled = false
        app?.healthEnabled = false
        return try BackupBusinessSnapshot.Settings(
            profile: rows(UserProfileRecord.self).first { $0.id == EverlyUserProfile.currentUserID }?.domainModel,
            app: app,
            display: display.read(), automation: automation.read(), modelServices: modelServices,
            displayUpdatedAt: LocalPreferenceRecord.find(.display, in: context)?.updatedAt,
            automationUpdatedAt: LocalPreferenceRecord.find(.automation, in: context)?.updatedAt
        )
    }

    private func rows<Row: PersistentModel>(_ type: Row.Type) throws -> [Row] {
        try context.fetch(FetchDescriptor<Row>())
    }
}
