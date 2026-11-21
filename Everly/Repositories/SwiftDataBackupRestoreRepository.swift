import Foundation
import SwiftData

@MainActor
final class SwiftDataBackupRestoreRepository {
    private let context: ModelContext
    private let snapshots: any BackupSnapshotReading

    init(context: ModelContext, snapshots: any BackupSnapshotReading) {
        self.context = context
        self.snapshots = snapshots
    }

    func plan(_ manifest: BackupManifest, at date: Date) throws -> BackupBusinessMerge {
        let configurations = try SwiftDataModelConfigurationRepository(context: context).fetchConfigurations()
        let keyed = Set(configurations.filter { !$0.apiKey.isEmpty }.map(\.capability))
        return try BackupBusinessMerge.plan(
            local: snapshots.snapshot(), incoming: manifest, restoredAt: date, localKeyedCapabilities: keyed
        )
    }

    func keylessServices(importedBy plan: BackupBusinessMerge) throws -> Int {
        let local = try SwiftDataModelConfigurationRepository(context: context).fetchConfigurations()
        let keyed = Set(local.filter { !$0.apiKey.isEmpty }.map(\.capability))
        let imported = plan.changes[.modelServices]?.upsertIDs ?? []
        return plan.merged.settings.modelServices.filter {
            imported.contains($0.capability.rawValue) && $0.isEnabled && !$0.followsChatConfiguration
                && !$0.baseURL.isEmpty && !keyed.contains($0.capability)
        }.count
    }

    /// Changes and tombstones commit together. Restore callers must install
    /// and verify the media first, and reconcile their journal on any failure.
    func commit(_ plan: BackupBusinessMerge) throws {
        try Task.checkCancellation()
        guard !context.hasChanges else { throw EverlyError.persistenceFailed }
        let priorAutosave = context.autosaveEnabled
        context.autosaveEnabled = false
        defer { context.autosaveEnabled = priorAutosave }
        do {
            let data = plan.merged
            let keys = try SwiftDataModelConfigurationRepository(context: context).fetchConfigurations()
            let localKeys = Dictionary(uniqueKeysWithValues: keys.map { ($0.capability, $0.apiKey) })
            let messages = try BackupRecordMerge.index(data.chats.messages, id: \.id)
            try applyTables(data, changes: plan.changes, messages: messages, localKeys: localKeys)
            let settings = data.settings
            if plan.installsDisplayPreferences, let date = settings.displayUpdatedAt {
                context.insert(try LocalPreferenceRecord(.display, value: settings.display, updatedAt: date))
            }
            if plan.installsAutomationPreferences, let date = settings.automationUpdatedAt {
                context.insert(try LocalPreferenceRecord(.automation, value: settings.automation, updatedAt: date))
            }
            for value in plan.tombstones {
                context.insert(BackupTombstoneRecord(value))
            }
            if context.hasChanges {
                try Task.checkCancellation()
                try context.save()
            }
        } catch {
            context.rollback()
            throw error
        }
    }

    private func applyTables(
        _ data: BackupBusinessSnapshot,
        changes: [BackupTombstone.Table: BackupBusinessMerge.Change],
        messages: [String: EverlyMessage],
        localKeys: [ModelCapability: String]
    ) throws {
        try stage(changes[.characters], rows: data.characters, id: \.definition.id,
                  record: CharacterRecord.self, recordID: \.id) { row in
            self.context.insert(CharacterLockRecord(row.lock))
            if let identity = row.definition.identity {
                self.context.insert(try CharacterIdentityRecord(characterID: row.definition.id, identity: identity))
            }
            return CharacterRecord(character: row.definition)
        }
        try stage(changes[.conversations], rows: data.chats.conversations, id: \.id,
                  record: ConversationRecord.self, recordID: \.id) { row in
            return ConversationRecord(conversation: row)
        }
        try stage(changes[.messages], rows: data.chats.messages, id: \.id,
                  record: MessageRecord.self, recordID: \.id) { row in
            return MessageRecord(message: row)
        }
        try stage(changes[.attachments], rows: data.chats.attachments, id: \.id,
                  record: AttachmentRecord.self, recordID: \.id) { row in
            return AttachmentRecord(attachment: row)
        }
        try stage(changes[.documents], rows: data.chats.documents, id: \.id,
                  record: DocumentAttachmentRecord.self, recordID: \.id) { row in
            return DocumentAttachmentRecord(row)
        }
        try stage(changes[.digests], rows: data.chats.digests, id: \.id,
                  record: ConversationDigestRecord.self, recordID: \.id) { row in
            return ConversationDigestRecord(digest: row)
        }
        try stage(changes[.audiences], rows: data.chats.audiences, id: \.messageID,
                  record: GroupMessageAudienceRecord.self, recordID: \.id) { row in
            return try self.audienceRecord(row, messages: messages)
        }
        try stage(changes[.chatEvents], rows: data.chats.events, id: \.messageID,
                  record: ChatEventRecord.self, recordID: \.id) { row in
            return try self.chatEventRecord(row, messages: messages)
        }
        try stage(changes[.excerpts], rows: data.chats.excerpts, id: \.messageID,
                  record: ChatExcerptRecord.self, recordID: \.id) { row in
            return ChatExcerptRecord(backup: row)
        }
        try stage(changes[.relationshipIndicators], rows: data.relationships.indicators, id: \.id,
                  record: RelationshipRecord.self, recordID: \.id) { row in
            return RelationshipRecord(relationship: row)
        }
        try stage(changes[.groups], rows: data.relationships.groups, id: \.id,
                  record: RelationshipGroupRecord.self, recordID: \.id) { row in
            return RelationshipGroupRecord(group: row)
        }
        try stage(changes[.confirmedRelationships], rows: data.relationships.confirmed, id: \.characterID,
                  record: ConfirmedRelationshipRecord.self, recordID: \.characterID) { row in
            return ConfirmedRelationshipRecord(row)
        }
        try stage(changes[.proposals], rows: data.relationships.proposals, id: \.id.uuidString,
                  record: RelationshipProposalRecord.self, recordID: \.id.uuidString) { row in
            return RelationshipProposalRecord(row)
        }
        try stage(changes[.relationshipEvents], rows: data.relationships.events, id: \.id.uuidString,
                  record: RelationshipEventRecord.self, recordID: \.id.uuidString) { row in
            return RelationshipEventRecord(row)
        }
        try stage(changes[.growth], rows: data.relationships.growth, id: \.messageID,
                  record: RelationshipGrowthRecord.self, recordID: \.messageID) { row in
            return try self.growthRecord(row, messages: messages)
        }
        try stage(changes[.memories], rows: data.relationships.memories, id: \.id,
                  record: MemoryRecord.self, recordID: \.id) { row in
            self.context.insert(MemoryMetadataRecord(
                memoryID: row.id, characterID: row.characterID, source: row.source,
                importance: row.importance, visibility: row.visibility, updatedAt: row.updatedAt
            ))
            return MemoryRecord(memory: row)
        }
        try stage(changes[.memorySources], rows: data.relationships.memorySources, id: \.memoryID,
                  record: MemoryProvenanceRecord.self, recordID: \.memoryID) { row in
            return MemoryProvenanceRecord(memoryID: row.memoryID, evidence: row.provenance)
        }
        try stage(changes[.emotions], rows: data.activity.emotions, id: \.emotion.characterID,
                  record: CharacterEmotionRecord.self, recordID: \.characterID) { row in
            return CharacterEmotionRecord(emotion: row.emotion, createdAt: row.createdAt)
        }
        try stage(changes[.lifeEvents], rows: data.activity.lifeEvents, id: \.id,
                  record: CharacterLifeEventRecord.self, recordID: \.id) { row in
            return CharacterLifeEventRecord(event: row)
        }
        try stage(changes[.socialBonds], rows: data.activity.bonds, id: \.id,
                  record: CharacterSocialBondRecord.self, recordID: \.id) { row in
            return CharacterSocialBondRecord(bond: row)
        }
        try stage(changes[.socialEvents], rows: data.activity.socialEvents, id: \.id,
                  record: CharacterSocialEventRecord.self, recordID: \.id) { row in
            return CharacterSocialEventRecord(event: row)
        }
        try stage(changes[.resourceUsage], rows: data.activity.resourceUsage, id: \.id,
                  record: ResourceUsageTallyRecord.self, recordID: \.id) { row in
            return ResourceUsageTallyRecord(usage: row)
        }
        try stage(changes[.workReceipts], rows: data.activity.workReceipts, id: \.id,
                  record: LocalWorkRecord.self, recordID: \.id) { row in
            return LocalWorkRecord(backup: row)
        }
        try stage(changes[.moments], rows: data.timeline.moments, id: \.id,
                  record: MomentRecord.self, recordID: \.id) { row in
            try MomentMetadataRecord.stage(for: row, in: self.context)
            return MomentRecord(moment: row)
        }
        try stage(changes[.comments], rows: data.timeline.comments, id: \.id,
                  record: MomentCommentRecord.self, recordID: \.id) { row in
            return MomentCommentRecord(comment: row)
        }
        try stage(changes[.reactions], rows: data.timeline.reactions, id: \.id,
                  record: MomentReactionRecord.self, recordID: \.id) { row in
            return MomentReactionRecord(reaction: row)
        }
        try stage(changes[.keepsakes], rows: data.timeline.keepsakes, id: \.id,
                  record: KeepsakeReferenceRecord.self, recordID: \.id) { row in
            return KeepsakeReferenceRecord(keepsake: row)
        }
        try stage(changes[.profile], rows: data.settings.profile.map { [$0] } ?? [], id: \.id,
                  record: UserProfileRecord.self, recordID: \.id) { row in
            return UserProfileRecord(profile: row)
        }
        try stage(changes[.appSettings], rows: data.settings.app.map { [$0] } ?? [], id: \.id,
                  record: AppSettingsRecord.self, recordID: \.id) { row in
            return try self.settingsRecord(row)
        }
        try stage(changes[.modelServices], rows: data.settings.modelServices, id: \.capability.rawValue,
                  record: ModelConfigurationRecord.self, recordID: \.capabilityRawValue) { row in
            return self.configurationRecord(row, localKeys: localKeys)
        }
        if let deletedCharacters = changes[.characters]?.deleteIDs, !deletedCharacters.isEmpty {
            try remove(CharacterIdentityRecord.self, by: \.characterID, in: deletedCharacters)
            try remove(CharacterLockRecord.self, by: \.characterID, in: deletedCharacters)
        }
        if let deleted = changes[.memories]?.deleteIDs, !deleted.isEmpty {
            try remove(MemoryMetadataRecord.self, by: \.memoryID, in: deleted)
        }
        if let deleted = changes[.moments]?.deleteIDs, !deleted.isEmpty {
            try MomentMetadataRecord.delete(momentIDs: deleted, in: context)
        }
        try stageExtractions(data.chats.extractions, documentChanges: changes[.documents])
        if !changes.isEmpty {
            // Derived indexes reload lazily from the effective messages/files.
            try context.fetch(FetchDescriptor<VisibleContentVectorRecord>()).forEach(context.delete)
            try context.fetch(FetchDescriptor<DocumentIndexRecord>()).forEach(context.delete)
        }
    }

    private func stage<Row, Record: PersistentModel>(
        _ change: BackupBusinessMerge.Change?, rows: [Row], id: (Row) -> String,
        record: Record.Type, recordID: (Record) -> String, make: (Row) throws -> Record
    ) throws {
        guard let change else { return }
        try Task.checkCancellation()
        try remove(record, by: recordID, in: change.deleteIDs)
        for row in rows where change.upsertIDs.contains(id(row)) {
            context.insert(try make(row))
        }
    }

    private func remove<Record: PersistentModel>(
        _ kind: Record.Type, by id: (Record) -> String, in ids: Set<String>
    ) throws {
        guard !ids.isEmpty else { return }
        for value in try context.fetch(FetchDescriptor<Record>()) where ids.contains(id(value)) {
            context.delete(value)
        }
    }

    private func stageExtractions(
        _ extractions: [DocumentExtraction], documentChanges: BackupBusinessMerge.Change?
    ) throws {
        let replaced = documentChanges?.upsertIDs ?? []
        let deleted = documentChanges?.deleteIDs ?? []
        try remove(DocumentExtractionRecord.self, by: \.attachmentID, in: deleted.union(replaced))
        let current = Set(try context.fetch(FetchDescriptor<DocumentExtractionRecord>()).map(\.attachmentID))
        for extraction in extractions where !current.contains(extraction.attachmentID) {
            context.insert(DocumentExtractionRecord(extraction: extraction, savedAt: .now))
        }
    }

    private func audienceRecord(
        _ row: BackupBusinessSnapshot.Audience, messages: [String: EverlyMessage]
    ) throws -> GroupMessageAudienceRecord {
        guard let message = messages[row.messageID] else { throw BackupSnapshotValidation.Failure.invalidChat }
        return GroupMessageAudienceRecord(message: message, participantIDs: row.participantIDs)
    }

    private func chatEventRecord(
        _ row: BackupBusinessSnapshot.Event, messages: [String: EverlyMessage]
    ) throws -> ChatEventRecord {
        guard let message = messages[row.messageID] else { throw BackupSnapshotValidation.Failure.invalidChat }
        let record = ChatEventRecord(event: row.event, message: message)
        record.createdAt = row.createdAt
        record.updatedAt = row.updatedAt
        return record
    }

    private func growthRecord(
        _ row: BackupBusinessSnapshot.Growth, messages: [String: EverlyMessage]
    ) throws -> RelationshipGrowthRecord {
        guard let message = messages[row.messageID] else { throw BackupSnapshotValidation.Failure.invalidRelationship }
        let record = RelationshipGrowthRecord(message: MessageRecord(message: message), characterID: row.characterID, signal: row.signal)
        record.occurredAt = row.occurredAt
        return record
    }

    private func configurationRecord(
        _ row: BackupBusinessSnapshot.ModelService, localKeys: [ModelCapability: String]
    ) -> ModelConfigurationRecord {
        ModelConfigurationRecord(configuration: .init(
            capability: row.capability, baseURL: row.baseURL, apiKey: localKeys[row.capability] ?? "",
            modelName: row.modelName, isEnabled: row.isEnabled,
            followsChatConfiguration: row.followsChatConfiguration, updatedAt: row.updatedAt
        ))
    }

    private func settingsRecord(_ row: EverlyAppSettings) throws -> AppSettingsRecord {
        let id = EverlyAppSettings.singletonID
        var updated = row
        let current = try context.fetch(FetchDescriptor<AppSettingsRecord>(predicate: #Predicate { $0.id == id })).first
        // The destination's privacy switches require local authorization.
        updated.locationEnabled = current?.locationEnabled ?? false
        updated.weatherEnabled = current?.weatherEnabled ?? false
        updated.calendarEnabled = current?.calendarEnabled ?? false
        updated.healthEnabled = current?.healthEnabled ?? false
        return AppSettingsRecord(settings: updated)
    }
}
