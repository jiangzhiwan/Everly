import Foundation
import SwiftData

@MainActor
private enum RepositoryPersistence {
    static func save(_ context: ModelContext) throws {
        do {
            try context.save()
        } catch {
            throw EverlyError.persistenceFailed
        }
    }
}

@MainActor
final class SwiftDataCharacterRepository: CharacterRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func fetchCharacters(includeArchived: Bool) throws -> [EverlyCharacter] {
        let descriptor = FetchDescriptor<CharacterRecord>(
            sortBy: [SortDescriptor(\CharacterRecord.updatedAt, order: .reverse)]
        )
        let records = try context.fetch(descriptor)
        let identities = try context.fetch(FetchDescriptor<CharacterIdentityRecord>())
        let byID = Dictionary(uniqueKeysWithValues: identities.map { ($0.characterID, $0) })
        return try records.filter { includeArchived || !$0.isArchived }.map {
            var character = $0.domainModel
            character.identity = try byID[$0.id]?.value()
            return character
        }
    }

    func character(id: String) throws -> EverlyCharacter? {
        guard let record = try record(id: id) else { return nil }
        return try domainModel(record)
    }

    func lock(characterID: String) throws -> CharacterLock? {
        guard let character = try record(id: characterID) else { return nil }
        if let lock = try CharacterLockRecord.find(characterID: characterID, in: context) {
            return try lock.lock()
        }
        // Historic local characters are already formal; no confirmation or new fact is invented.
        return CharacterLock(characterID: characterID, lockedAt: character.createdAt, source: .existing)
    }

    func create(_ character: EverlyCharacter, source: CharacterCreationSource) throws {
        guard try record(id: character.id) == nil,
              try CharacterLockRecord.find(characterID: character.id, in: context) == nil,
              try CharacterIdentityRecord.find(characterID: character.id, in: context) == nil else {
            throw EverlyError.characterDefinitionLocked
        }
        let identity: CharacterIdentityRecord?
        if let definition = character.identity {
            guard definition.isAdult else { throw CharacterDefinitionError.adultAgeRequired }
            guard definition.fitsTextLimits else { throw CharacterDefinitionError.detailsTooLong }
            identity = try CharacterIdentityRecord(characterID: character.id, identity: definition)
        } else {
            guard source == .existing else { throw CharacterDefinitionError.adultAgeRequired }
            identity = nil
        }
        context.insert(CharacterRecord(character: character))
        context.insert(CharacterLockRecord(CharacterLock(
            characterID: character.id, lockedAt: character.createdAt, source: source
        )))
        if let identity { context.insert(identity) }
        try commit()
    }

    func save(_ character: EverlyCharacter) throws {
        if try record(id: character.id) != nil {
            try updateActivity(character)
        } else {
            try create(character, source: .existing)
        }
    }

    func updateActivity(_ character: EverlyCharacter) throws {
        guard let existing = try record(id: character.id) else { throw EverlyError.itemNotFound }
        guard character.hasSameLockedDefinition(as: try domainModel(existing)) else {
            throw EverlyError.characterDefinitionLocked
        }
        existing.updateActivity(with: character)
        try commit()
    }

    private func commit() throws {
        do {
            try RepositoryPersistence.save(context)
        } catch {
            context.rollback()
            throw error
        }
    }

    func setArchived(_ isArchived: Bool, characterID: String) throws {
        guard let existing = try record(id: characterID) else {
            throw EverlyError.itemNotFound
        }
        existing.isArchived = isArchived
        existing.updatedAt = .now
        try RepositoryPersistence.save(context)
    }

    func deleteCharacter(id: String) throws {
        guard let existing = try record(id: id) else { return }
        let tasks = try context.fetch(FetchDescriptor<LocalWorkRecord>(
            predicate: #Predicate { $0.scopeID == id }
        ))
        let lock = try CharacterLockRecord.find(characterID: id, in: context)
        let identity = try CharacterIdentityRecord.find(characterID: id, in: context)
        if let lock { context.deleteTracked(lock) }
        if let identity { context.deleteTracked(identity) }
        tasks.forEach(context.deleteTracked)
        context.deleteTracked(existing)
        try commit()
    }

    private func record(id: String) throws -> CharacterRecord? {
        var descriptor = FetchDescriptor<CharacterRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func domainModel(_ record: CharacterRecord) throws -> EverlyCharacter {
        var character = record.domainModel
        character.identity = try CharacterIdentityRecord.find(characterID: record.id, in: context)?.value()
        return character
    }
}

/// Computes and commits the character deletion scope in one SwiftData context save.
@MainActor
final class SwiftDataCharacterDeletionRepository: CharacterDeletionRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func deleteCharacter(
        id: String,
        cascadeRelatedData: Bool
    ) throws -> CharacterDeletionResult {
        let characterID = id
        var characterDescriptor = FetchDescriptor<CharacterRecord>(
            predicate: #Predicate { $0.id == characterID }
        )
        characterDescriptor.fetchLimit = 1
        guard let character = try context.fetch(characterDescriptor).first else {
            return CharacterDeletionResult(mediaRelativePaths: [])
        }
        let scopedWork = try context.fetch(FetchDescriptor<LocalWorkRecord>(
            predicate: #Predicate { $0.scopeID == characterID }
        ))

        var mediaPaths = Set<String>()
        if let avatarPath = character.avatarPath {
            mediaPaths.insert(avatarPath)
        }

        do {
            if cascadeRelatedData {
                try deleteRelatedContent(characterID: characterID, mediaPaths: &mediaPaths)
            }
            if let lock = try CharacterLockRecord.find(characterID: characterID, in: context) {
                context.deleteTracked(lock)
            }
            if let identity = try CharacterIdentityRecord.find(characterID: characterID, in: context) {
                context.deleteTracked(identity)
            }
            scopedWork.forEach(context.deleteTracked)
            context.deleteTracked(character)
            let retained = try SwiftDataMediaReferences(context: context).referencedPaths()
            try RepositoryPersistence.save(context)
            return CharacterDeletionResult(mediaRelativePaths: SwiftDataMediaReferences.unreferenced(mediaPaths, keeping: retained))
        } catch {
            context.rollback()
            throw error
        }
    }

    private func deleteRelatedContent(
        characterID: String,
        mediaPaths: inout Set<String>
    ) throws {
        let conversations = try context.fetch(FetchDescriptor<ConversationRecord>())
            .filter { $0.participantIDs.contains(characterID) }
        let conversationIDs = Set(conversations.map(\.id))

        let messages = try context.fetch(FetchDescriptor<MessageRecord>())
            .filter { conversationIDs.contains($0.conversationID) }
        let messageIDs = Set(messages.map(\.id))
        let digests = try context.fetch(FetchDescriptor<ConversationDigestRecord>())
            .filter { conversationIDs.contains($0.conversationID) }

        let moments = try context.fetch(FetchDescriptor<MomentRecord>())
            .filter { $0.authorID == characterID }
        let momentIDs = Set(moments.map(\.id))
        try MomentMetadataRecord.delete(momentIDs: momentIDs, in: context)
        try SwiftDataMomentEffects.clear(momentIDs: momentIDs, in: context)

        let attachments = try context.fetch(FetchDescriptor<AttachmentRecord>())
            .filter { attachment in
                attachment.messageID.map(messageIDs.contains) == true
                    || attachment.momentID.map(momentIDs.contains) == true
            }
        for attachment in attachments {
            mediaPaths.insert(attachment.relativePath)
            if let thumbnailPath = attachment.thumbnailRelativePath {
                mediaPaths.insert(thumbnailPath)
            }
        }

        let memories = try context.fetch(FetchDescriptor<MemoryRecord>())
            .filter { $0.characterID == characterID }
        let relationships = try context.fetch(FetchDescriptor<RelationshipRecord>())
            .filter { $0.characterID == characterID }
        let comments = try context.fetch(FetchDescriptor<MomentCommentRecord>())
            .filter { momentIDs.contains($0.momentID) || $0.authorID == characterID }
        let reactions = try context.fetch(FetchDescriptor<MomentReactionRecord>())
            .filter { momentIDs.contains($0.momentID) || $0.actorID == characterID }

        try SwiftDataConfirmedRelationshipRepository(context: context).clear(characterID: characterID)
        try SwiftDataCharacterActivityRepository.clearActivity(characterID: characterID, in: context)
        try SwiftDataMemoryMetadataCleanup.deleteMetadata(
            memoryIDs: Set(memories.map(\.id)), in: context
        )
        try context.fetch(FetchDescriptor<KeepsakeReferenceRecord>(
            predicate: #Predicate { $0.characterID == characterID }
        )).forEach(context.deleteTracked)
        try DocumentAttachmentRecord.forAttachments(attachments, in: context).forEach(context.deleteTracked)
        try DocumentExtractionRecord.forAttachments(attachments, in: context).forEach(context.deleteTracked)
        try DocumentIndexRecord.delete(for: attachments, in: context)
        try VisibleContentVectorRecord.delete(
            conversationIDs: Array(conversationIDs), momentIDs: Array(momentIDs), in: context
        )
        try ChatExcerptRecord.removeLinks(messageIDs: messageIDs, in: context)
        try ChatEventRecord.remove(messageIDs: messageIDs, in: context)
        try KeepsakeReferenceRecord.removeChatReferences(messageIDs: messageIDs, in: context)
        try GroupMessageAudienceRecord.remove(messageIDs: messageIDs, in: context)
        attachments.forEach(context.deleteTracked)
        messages.forEach(context.deleteTracked)
        digests.forEach(context.deleteTracked)
        conversations.forEach(context.deleteTracked)
        memories.forEach(context.deleteTracked)
        relationships.forEach(context.deleteTracked)
        comments.forEach(context.deleteTracked)
        reactions.forEach(context.deleteTracked)
        moments.forEach(context.deleteTracked)

        let groups = try context.fetch(FetchDescriptor<RelationshipGroupRecord>())
        for group in groups where group.characterIDs.contains(characterID) {
            group.characterIDs.removeAll { $0 == characterID }
            group.updatedAt = .now
        }
    }
}

@MainActor
final class SwiftDataConversationRepository: ConversationRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func fetchConversations() throws -> [EverlyConversation] {
        let descriptor = FetchDescriptor<ConversationRecord>(
            sortBy: [SortDescriptor(\ConversationRecord.updatedAt, order: .reverse)]
        )
        return try context.fetch(descriptor)
            .sorted { left, right in
                if left.isPinned != right.isPinned {
                    return left.isPinned
                }
                return left.updatedAt > right.updatedAt
            }
            .map(\.domainModel)
    }

    func conversation(id: String) throws -> EverlyConversation? {
        try conversationRecord(id: id)?.domainModel
    }

    func save(_ conversation: EverlyConversation) throws {
        if let existing = try conversationRecord(id: conversation.id) {
            if existing.title != conversation.title {
                try VisibleContentVectorRecord.delete(conversationIDs: [conversation.id], in: context)
            }
            if existing.kindRawValue == EverlyConversationKind.group.rawValue,
               conversation.kind != .group || Set(existing.participantIDs) != Set(conversation.participantIDs) {
                try digests(conversationID: conversation.id).forEach(context.deleteTracked)
            }
            if existing.kindRawValue == EverlyConversationKind.direct.rawValue,
               conversation.kind != .direct || existing.participantIDs != conversation.participantIDs {
                try RelationshipGrowthRecord.clear(conversationID: conversation.id, in: context)
            }
            existing.update(with: conversation)
        } else {
            context.insert(ConversationRecord(conversation: conversation))
        }
        try RepositoryPersistence.save(context)
    }

    func deleteConversation(id: String) throws {
        try VisibleContentVectorRecord.delete(conversationIDs: [id], in: context)
        try RelationshipGrowthRecord.clear(conversationID: id, in: context)
        let messageRecords = try messages(conversationID: id)
        try ChatExcerptRecord.removeLinks(messageIDs: Set(messageRecords.map(\.id)), in: context)
        try ChatEventRecord.remove(messageIDs: Set(messageRecords.map(\.id)), in: context)
        try KeepsakeReferenceRecord.removeChatReferences(messageIDs: Set(messageRecords.map(\.id)), in: context)
        try GroupMessageAudienceRecord.remove(messageIDs: Set(messageRecords.map(\.id)), in: context)
        messageRecords.forEach(context.deleteTracked)
        let digestRecords = try digests(conversationID: id)
        digestRecords.forEach(context.deleteTracked)
        if let conversation = try conversationRecord(id: id) {
            context.deleteTracked(conversation)
        }
        try RepositoryPersistence.save(context)
    }

    func fetchMessages(conversationID: String) throws -> [EverlyMessage] {
        try messages(conversationID: conversationID).map(\.domainModel)
    }

    func chatEvents(for messages: [EverlyMessage]) throws -> [String: ChatEvent] {
        let candidates = messages.reduce(into: [String: EverlyMessage]()) { result, message in
            if message.senderID == EverlyUserProfile.currentUserID, message.role == .user, message.status == .sent {
                result[message.id] = message
            }
        }
        let rows = try ChatEventRecord.find(messageIDs: Set(candidates.keys), in: context)
        var events: [String: ChatEvent] = [:]
        for record in rows {
            guard let candidate = candidates[record.id], candidate.conversationID == record.conversationID,
                  let source = try messageRecord(id: record.id),
                  source.conversationID == record.conversationID,
                  source.senderID == candidate.senderID,
                  source.roleRawValue == ChatRole.user.rawValue,
                  source.statusRawValue == MessageStatus.sent.rawValue,
                  source.text == candidate.text, source.createdAt == record.createdAt,
                  ChatEvent.normalizedTitle(source.text) == source.text,
                  try conversationRecord(id: source.conversationID) != nil,
                  let event = record.event else { continue }
            events[record.id] = event
        }
        return events
    }

    func fetchSharedGroupMessages(
        conversationID: String, participantIDs: Set<String>, candidateIDs: Set<String>?
    ) throws -> [EverlyMessage] {
        guard !participantIDs.isEmpty,
              let conversation = try conversationRecord(id: conversationID),
              conversation.kindRawValue == EverlyConversationKind.group.rawValue,
              Set(conversation.participantIDs) == participantIDs else { return [] }
        let records: [MessageRecord]
        if let candidateIDs {
            let batchSize = 200
            let ids = Array(candidateIDs)
            records = try stride(from: 0, to: ids.count, by: batchSize).flatMap { offset in
                let batch = Array(ids[offset..<min(offset + batchSize, ids.count)])
                return try context.fetch(FetchDescriptor<MessageRecord>(predicate: #Predicate {
                    $0.conversationID == conversationID && batch.contains($0.id)
                }))
            }
        } else {
            records = try messages(conversationID: conversationID)
        }
        let audience = try GroupMessageAudienceRecord.find(messageIDs: Set(records.map(\.id)), in: context)
        let sharedIDs = Set(audience.lazy.filter {
            $0.conversationID == conversationID && participantIDs.isSubset(of: Set($0.participantIDs))
        }.map(\.id))
        return records.filter {
            sharedIDs.contains($0.id) && $0.statusRawValue == MessageStatus.sent.rawValue
        }.map(\.domainModel).sorted {
            $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt
        }
    }

    func fetchHistoryPage(
        conversationID: String, before cursor: ConversationHistoryCursor?, limit: Int
    ) throws -> ConversationHistoryPage {
        try SwiftDataConversationHistory(context: context).page(
            conversationID: conversationID, before: cursor, limit: limit
        )
    }

    func fetchHistory(around focus: ConversationHistoryFocus) throws -> [EverlyMessage]? {
        guard try conversationRecord(id: focus.conversationID) != nil else { return nil }
        return try SwiftDataConversationHistory(context: context).around(focus)
    }

    func fetchMessageOverview(conversationID: String, lastReadAt: Date?) throws -> ConversationMessageOverview {
        try SwiftDataConversationHistory(context: context).overview(
            conversationID: conversationID, lastReadAt: lastReadAt
        )
    }

    func save(_ message: EverlyMessage) throws {
        if let existing = try messageRecord(id: message.id) {
            if existing.text != message.text || existing.senderName != message.senderName
                || existing.senderID != message.senderID
                || existing.roleRawValue != message.role.rawValue || existing.statusRawValue != message.status.rawValue
                || existing.conversationID != message.conversationID || existing.attachmentIDs != message.attachmentIDs {
                try VisibleContentVectorRecord.delete(messageIDs: [message.id], in: context)
                try ChatExcerptRecord.removeLinks(messageIDs: [message.id], in: context)
                try RelationshipGrowthRecord.invalidate(messageIDs: [message.id], in: context)
                if existing.text != message.text || existing.senderID != message.senderID
                    || existing.roleRawValue != message.role.rawValue || existing.statusRawValue != message.status.rawValue
                    || existing.conversationID != message.conversationID {
                    try ChatEventRecord.remove(messageIDs: [message.id], in: context)
                    try KeepsakeReferenceRecord.removeChatReferences(messageIDs: [message.id], in: context)
                }
                if existing.statusRawValue == MessageStatus.sent.rawValue {
                    try invalidateGroupDigests(conversationID: existing.conversationID)
                }
            }
            existing.update(with: message)
        } else {
            let conversation = try conversationRecord(id: message.conversationID)
            context.insert(MessageRecord(message: message))
            GroupMessageAudienceRecord.insert(for: message, in: conversation, context: context)
        }
        try RepositoryPersistence.save(context)
    }

    func deleteMessage(id: String) throws {
        guard let existing = try messageRecord(id: id) else { return }
        try VisibleContentVectorRecord.delete(messageIDs: [id], in: context)
        try ChatExcerptRecord.removeLinks(messageIDs: [id], in: context)
        try ChatEventRecord.remove(messageIDs: [id], in: context)
        try KeepsakeReferenceRecord.removeChatReferences(messageIDs: [id], in: context)
        try GroupMessageAudienceRecord.remove(messageIDs: [id], in: context)
        try RelationshipGrowthRecord.invalidate(messageIDs: [id], in: context)
        if existing.statusRawValue == MessageStatus.sent.rawValue {
            try invalidateGroupDigests(conversationID: existing.conversationID)
        }
        context.deleteTracked(existing)
        try RepositoryPersistence.save(context)
    }

    func deleteMessages(conversationID: String) throws {
        try RelationshipGrowthRecord.clear(conversationID: conversationID, in: context)
        try VisibleContentVectorRecord.delete(conversationIDs: [conversationID], in: context)
        let records = try messages(conversationID: conversationID)
        try ChatExcerptRecord.removeLinks(messageIDs: Set(records.map(\.id)), in: context)
        try ChatEventRecord.remove(messageIDs: Set(records.map(\.id)), in: context)
        try KeepsakeReferenceRecord.removeChatReferences(messageIDs: Set(records.map(\.id)), in: context)
        try GroupMessageAudienceRecord.remove(messageIDs: Set(records.map(\.id)), in: context)
        try invalidateGroupDigests(conversationID: conversationID)
        records.forEach(context.deleteTracked)
        try RepositoryPersistence.save(context)
    }

    func deleteMessages(conversationID: String, after date: Date) throws {
        let records = try messages(conversationID: conversationID)
            .filter { $0.createdAt > date }
        try RelationshipGrowthRecord.invalidate(messageIDs: Set(records.map(\.id)), in: context)
        try VisibleContentVectorRecord.delete(messageIDs: records.map(\.id), in: context)
        try ChatExcerptRecord.removeLinks(messageIDs: Set(records.map(\.id)), in: context)
        try ChatEventRecord.remove(messageIDs: Set(records.map(\.id)), in: context)
        try KeepsakeReferenceRecord.removeChatReferences(messageIDs: Set(records.map(\.id)), in: context)
        try GroupMessageAudienceRecord.remove(messageIDs: Set(records.map(\.id)), in: context)
        try invalidateGroupDigests(conversationID: conversationID)
        records.forEach(context.deleteTracked)
        try RepositoryPersistence.save(context)
    }

    func fetchDigests(conversationID: String) throws -> [ConversationDigest] {
        try digests(conversationID: conversationID).map(\.domainModel)
    }

    func save(_ digest: ConversationDigest) throws {
        if let existing = try digestRecord(id: digest.id) {
            existing.conversationID = digest.conversationID
            existing.text = digest.text
            existing.coveredUntil = digest.coveredUntil
        } else {
            context.insert(ConversationDigestRecord(digest: digest))
        }
        try RepositoryPersistence.save(context)
    }

    func deleteDigest(id: String) throws {
        guard let existing = try digestRecord(id: id) else { return }
        context.deleteTracked(existing)
        try RepositoryPersistence.save(context)
    }

    func deleteDigests(conversationID: String) throws {
        try digests(conversationID: conversationID).forEach(context.deleteTracked)
        try RepositoryPersistence.save(context)
    }

    private func conversationRecord(id: String) throws -> ConversationRecord? {
        var descriptor = FetchDescriptor<ConversationRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func messages(conversationID: String) throws -> [MessageRecord] {
        let descriptor = FetchDescriptor<MessageRecord>(
            predicate: #Predicate { $0.conversationID == conversationID },
            sortBy: [SortDescriptor(\MessageRecord.createdAt)]
        )
        return try context.fetch(descriptor)
    }

    private func messageRecord(id: String) throws -> MessageRecord? {
        var descriptor = FetchDescriptor<MessageRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func digests(conversationID: String) throws -> [ConversationDigestRecord] {
        let descriptor = FetchDescriptor<ConversationDigestRecord>(
            predicate: #Predicate { $0.conversationID == conversationID },
            sortBy: [SortDescriptor(\ConversationDigestRecord.coveredUntil)]
        )
        return try context.fetch(descriptor)
    }

    private func digestRecord(id: String) throws -> ConversationDigestRecord? {
        var descriptor = FetchDescriptor<ConversationDigestRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func invalidateGroupDigests(conversationID: String) throws {
        if try conversationRecord(id: conversationID)?.kindRawValue == EverlyConversationKind.group.rawValue {
            try digests(conversationID: conversationID).forEach(context.deleteTracked)
        }
    }
}

@MainActor
final class SwiftDataAttachmentRepository: AttachmentRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func fetchAttachments() throws -> [EverlyAttachment] {
        let descriptor = FetchDescriptor<AttachmentRecord>(
            sortBy: [SortDescriptor(\AttachmentRecord.createdAt)]
        )
        return try context.fetch(descriptor).map(\.domainModel)
    }

    func attachment(id: String) throws -> EverlyAttachment? {
        try record(id: id)?.domainModel
    }

    func fetchAttachments(messageID: String) throws -> [EverlyAttachment] {
        let descriptor = FetchDescriptor<AttachmentRecord>(
            predicate: #Predicate { $0.messageID == messageID },
            sortBy: [SortDescriptor(\AttachmentRecord.createdAt)]
        )
        return try context.fetch(descriptor).map(\.domainModel)
    }

    func fetchAttachments(momentID: String) throws -> [EverlyAttachment] {
        let descriptor = FetchDescriptor<AttachmentRecord>(
            predicate: #Predicate { $0.momentID == momentID },
            sortBy: [SortDescriptor(\AttachmentRecord.createdAt)]
        )
        return try context.fetch(descriptor).map(\.domainModel)
    }

    func save(_ attachment: EverlyAttachment) throws {
        if let existing = try record(id: attachment.id) {
            if existing.messageID != attachment.messageID || existing.momentID != attachment.momentID
                || existing.kindRawValue != attachment.kind.rawValue {
                try VisibleContentVectorRecord.delete(attachmentIDs: [attachment.id], in: context)
            }
            context.deleteTracked(existing)
        }
        context.insert(AttachmentRecord(attachment: attachment))
        try RepositoryPersistence.save(context)
    }

    func deleteAttachment(id: String) throws {
        guard let existing = try record(id: id) else { return }
        let repository = SwiftDataChatContentDeletionRepository(context: context)
        let plan = try repository.makePlan(scope: .attachments([existing.id]))
        try repository.apply(plan, updating: nil)
    }

    private func record(id: String) throws -> AttachmentRecord? {
        var descriptor = FetchDescriptor<AttachmentRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}

@MainActor
final class SwiftDataChatContentDeletionRepository: ChatContentDeletionRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func makePlan(scope: ChatContentDeletionScope) throws -> ChatContentDeletionPlan {
        let messages = try targetMessages(for: scope)
        let messageIDs = messages.map(\.id).sorted()
        let attachmentRecords = try targetAttachments(
            scope: scope,
            messageIDs: Set(messageIDs)
        )
        let candidates = SwiftDataMediaReferences.paths(of: attachmentRecords)
        let retained = candidates.isEmpty ? [] : try SwiftDataMediaReferences(context: context).referencedPaths(
            excludingAttachments: Set(attachmentRecords.map(\.id))
        )
        return ChatContentDeletionPlan(
            scope: scope,
            messageIDs: messageIDs,
            attachments: attachmentRecords.map(\.domainModel).sorted { $0.id < $1.id },
            mediaRelativePaths: SwiftDataMediaReferences.unreferenced(candidates, keeping: retained)
        )
    }

    func apply(_ plan: ChatContentDeletionPlan, updating message: EverlyMessage?) throws {
        guard try makePlan(scope: plan.scope) == plan else { throw EverlyError.persistenceFailed }
        do {
            let messageIDs = Set(plan.messageIDs)
            let attachmentIDs = Set(plan.attachments.map(\.id))
            let attachmentRecords = try fetchAllAttachments().filter { attachmentIDs.contains($0.id) }
            let documentRecords = try DocumentAttachmentRecord.forAttachments(attachmentRecords, in: context)
            let extractionRecords = try DocumentExtractionRecord.forAttachments(attachmentRecords, in: context)
            try DocumentIndexRecord.delete(for: attachmentRecords, in: context)
            let removedMessages = try fetchAllMessages().filter { messageIDs.contains($0.id) }
            var affectedMessages = removedMessages.filter { $0.statusRawValue == MessageStatus.sent.rawValue }
            if let message {
                guard case .branch(let scopeID, let boundary, false) = plan.scope,
                      message.conversationID == scopeID, message.createdAt == boundary,
                      !messageIDs.contains(message.id),
                      let existing = try messageRecord(id: message.id),
                      existing.conversationID == scopeID, existing.createdAt == boundary,
                      existing.domainModel.role == .user, message.role == .user
                else { throw EverlyError.persistenceFailed }
                // The event card has its own creation flow. It cannot be edited as a text branch.
                guard try ChatEventRecord.find(messageIDs: [message.id], in: context).isEmpty else {
                    throw EverlyError.persistenceFailed
                }
                try KeepsakeReferenceRecord.removeChatReferences(messageIDs: [message.id], in: context)
                // Also invalidate evidence for the edited message, whose stable ID is kept.
                affectedMessages.append(existing)
                existing.update(with: message)
            }
            try VisibleContentVectorRecord.delete(
                messageIDs: Array(messageIDs.union(affectedMessages.map(\.id))),
                attachmentIDs: Array(attachmentIDs), in: context
            )
            try ChatExcerptRecord.removeLinks(
                messageIDs: messageIDs.union(affectedMessages.map(\.id)), in: context
            )
            try ChatEventRecord.remove(messageIDs: messageIDs, in: context)
            try KeepsakeReferenceRecord.removeChatReferences(messageIDs: messageIDs, in: context)
            try GroupMessageAudienceRecord.remove(messageIDs: messageIDs, in: context)
            if let conversationID = conversationID(for: plan.scope) {
                let clearsHistory: Bool
                switch plan.scope {
                case .allMessages, .conversation: clearsHistory = true
                default: clearsHistory = false
                }
                if clearsHistory {
                    try RelationshipGrowthRecord.clear(conversationID: conversationID, in: context)
                } else {
                    try RelationshipGrowthRecord.invalidate(messageIDs: Set(affectedMessages.map(\.id)), in: context)
                }
                if clearsHistory || !affectedMessages.isEmpty {
                    try digests(conversationID: conversationID).forEach(context.deleteTracked)
                    let candidates = try context.fetch(FetchDescriptor<MemoryRecord>(
                        predicate: #Predicate { $0.conversationID == conversationID }
                    ))
                    try SwiftDataMemoryMetadataCleanup.deleteDerivedMemories(
                        candidates, affectedMessages: affectedMessages,
                        includesEntireConversation: clearsHistory, in: context
                    )
                }
            }
            removedMessages.forEach(context.deleteTracked)
            if case .conversation(let conversationID) = plan.scope,
               let conversation = try conversation(id: conversationID) {
                context.deleteTracked(conversation)
            }
            if !attachmentIDs.isEmpty {
                let now = Date.now
                for record in try fetchAllMessages() where record.attachmentIDs.contains(where: attachmentIDs.contains) {
                    record.attachmentIDs.removeAll(where: attachmentIDs.contains)
                    if record.attachmentIDs.isEmpty, record.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        try KeepsakeReferenceRecord.removeChatReferences(messageIDs: [record.id], in: context)
                    }
                    record.updatedAt = max(record.updatedAt, now)
                }
                for record in try context.fetch(FetchDescriptor<MomentRecord>())
                    where record.imageAttachmentIDs.contains(where: attachmentIDs.contains) {
                    record.imageAttachmentIDs.removeAll(where: attachmentIDs.contains)
                    record.updatedAt = max(record.updatedAt, now)
                }
            }
            documentRecords.forEach(context.deleteTracked)
            extractionRecords.forEach(context.deleteTracked)
            attachmentRecords.forEach(context.deleteTracked)
            try RepositoryPersistence.save(context)
        } catch {
            context.rollback()
            throw error
        }
    }

    private func targetMessages(for scope: ChatContentDeletionScope) throws -> [MessageRecord] {
        switch scope {
        case .attachments:
            return []
        case .message(let conversationID, let messageID):
            return try fetchAllMessages().filter {
                $0.conversationID == conversationID && $0.id == messageID
            }
        case .branch(let conversationID, let boundary, let includesBoundary):
            return try fetchAllMessages().filter {
                guard $0.conversationID == conversationID else { return false }
                return includesBoundary ? $0.createdAt >= boundary : $0.createdAt > boundary
            }
        case .allMessages(let conversationID), .conversation(let conversationID):
            return try fetchAllMessages().filter { $0.conversationID == conversationID }
        }
    }

    private func targetAttachments(
        scope: ChatContentDeletionScope,
        messageIDs: Set<String>
    ) throws -> [AttachmentRecord] {
        let allAttachments = try fetchAllAttachments()
        if case .attachments(let attachmentIDs) = scope {
            let ids = Set(attachmentIDs)
            return allAttachments.filter { ids.contains($0.id) }
        }
        return allAttachments.filter { record in
            record.messageID.map(messageIDs.contains) == true
        }
    }

    private func conversationID(for scope: ChatContentDeletionScope) -> String? {
        switch scope {
        case .attachments:
            return nil
        case .message(let conversationID, _),
             .branch(let conversationID, _, _),
             .allMessages(let conversationID),
             .conversation(let conversationID):
            return conversationID
        }
    }

    private func fetchAllMessages() throws -> [MessageRecord] {
        try context.fetch(FetchDescriptor<MessageRecord>())
    }

    private func fetchAllAttachments() throws -> [AttachmentRecord] {
        try context.fetch(FetchDescriptor<AttachmentRecord>())
    }

    private func messageRecord(id: String) throws -> MessageRecord? {
        var descriptor = FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func conversation(id: String) throws -> ConversationRecord? {
        var descriptor = FetchDescriptor<ConversationRecord>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func digests(conversationID: String) throws -> [ConversationDigestRecord] {
        try context.fetch(FetchDescriptor<ConversationDigestRecord>(
            predicate: #Predicate { $0.conversationID == conversationID }
        ))
    }
}

@MainActor
final class SwiftDataChatMediaMessageRepository: ChatMediaMessageRepository, DocumentAttachmentRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func save(
        message: EverlyMessage,
        attachments: [EverlyAttachment],
        marksRead: Bool
    ) throws -> EverlyConversation {
        try save(message: message, attachments: attachments, documents: [], marksRead: marksRead)
    }

    func save(
        event: ChatEvent, message: EverlyMessage, attachments: [EverlyAttachment],
        expectedConversation: EverlyConversation
    ) throws -> EverlyConversation {
        guard message.role == .user, message.senderID == EverlyUserProfile.currentUserID,
              message.status == .sent, message.replacesMessageID == nil,
              ChatEvent.normalizedTitle(message.text) == message.text,
              ChatEvent(kind: event.kind, storedDay: event.day) != nil,
              message.conversationID == expectedConversation.id,
              attachments.allSatisfy({ $0.kind == .image }),
              attachments.count <= ChatImageLimits.maximumAttachmentsPerMessage,
              let current = try conversationRecord(id: expectedConversation.id),
              current.kindRawValue == expectedConversation.kind.rawValue,
              Set(current.participantIDs) == Set(expectedConversation.participantIDs) else {
            throw EverlyError.persistenceFailed
        }
        return try save(message: message, attachments: attachments, documents: [], marksRead: true, event: event)
    }

    func document(attachmentID: String) throws -> DocumentAttachmentMetadata? {
        guard let attachment = try attachmentRecord(id: attachmentID),
              attachment.kindRawValue == AttachmentKind.file.rawValue,
              let record = try DocumentAttachmentRecord.find(id: attachmentID, in: context) else { return nil }
        return try record.metadata()
    }

    func extraction(attachmentID: String) throws -> DocumentExtraction? {
        guard let record = try DocumentExtractionRecord.find(id: attachmentID, in: context) else { return nil }
        return record.extraction()
    }

    func authorizedDocument(scope: DocumentIndexScope) throws -> DocumentAttachmentMetadata? {
        try authorizedDocumentRecord(scope)?.metadata()
    }

    func indexSnapshot(scope: DocumentIndexScope) throws -> DocumentIndexSnapshot? {
        guard let source = try authorizedIndexSource(scope),
              let extraction = source.extraction() else { return nil }
        let index = try DocumentIndexRecord.find(id: scope.attachmentID, in: context)
        let compatible = index.flatMap { index in
            index.sourceUpdatedAt == source.updatedAt
                && index.formatVersion == DocumentIndexSnapshot.formatVersion
                && (1...DocumentIndexSnapshot.maximumPayloadBytes).contains(index.payloadByteCount)
                ? index : nil
        }
        return DocumentIndexSnapshot(
            scope: scope,
            extraction: extraction,
            sourceUpdatedAt: source.updatedAt,
            sourcePayload: source.extractionJSON,
            indexRevision: index?.revision,
            indexPayload: compatible?.payload
        )
    }

    func isCurrentIndexSource(_ snapshot: DocumentIndexSnapshot) throws -> Bool {
        guard let source = try authorizedIndexSource(snapshot.scope) else { return false }
        return source.updatedAt == snapshot.sourceUpdatedAt && source.extractionJSON == snapshot.sourcePayload
    }

    func saveIndex(_ payload: Data, for snapshot: DocumentIndexSnapshot) throws {
        try Task.checkCancellation()
        guard (1...DocumentIndexSnapshot.maximumPayloadBytes).contains(payload.count) else {
            throw EverlyError.persistenceFailed
        }
        guard try isCurrentIndexSource(snapshot) else { return }
        let id = snapshot.scope.attachmentID
        let index = try DocumentIndexRecord.find(id: id, in: context)
        guard index?.revision == snapshot.indexRevision else { return }
        let now = Date.now
        do {
            if let index {
                index.replace(with: payload, sourceUpdatedAt: snapshot.sourceUpdatedAt, now: now)
            } else {
                context.insert(DocumentIndexRecord(
                    attachmentID: id, sourceUpdatedAt: snapshot.sourceUpdatedAt, payload: payload, now: now
                ))
            }
            try context.save()
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }

    private func authorizedIndexSource(_ scope: DocumentIndexScope) throws -> DocumentExtractionRecord? {
        guard let metadata = try authorizedDocumentRecord(scope),
              let extraction = try DocumentExtractionRecord.find(id: scope.attachmentID, in: context),
              extraction.formatRawValue == metadata.formatRawValue,
              extraction.extractionVersion == DocumentExtractionLimits.version else { return nil }
        return extraction
    }

    private func authorizedDocumentRecord(_ scope: DocumentIndexScope) throws -> DocumentAttachmentRecord? {
        guard let attachment = try attachmentRecord(id: scope.attachmentID),
              attachment.kindRawValue == AttachmentKind.file.rawValue,
              attachment.messageID == scope.messageID else { return nil }
        let messageID = scope.messageID
        var query = FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.id == messageID })
        query.fetchLimit = 1
        guard let message = try context.fetch(query).first,
              message.conversationID == scope.conversationID,
              message.roleRawValue == ChatRole.user.rawValue,
              message.statusRawValue == MessageStatus.sent.rawValue,
              message.attachmentIDs.contains(scope.attachmentID) else { return nil }
        return try DocumentAttachmentRecord.find(id: scope.attachmentID, in: context)
    }

    /// Extracted text is derived data: saving replaces any stale version in one transaction.
    func save(extraction: DocumentExtraction) throws {
        guard extraction.attachmentID.isEmpty == false,
              extraction.version == DocumentExtractionLimits.version,
              let record = try attachmentRecord(id: extraction.attachmentID),
              record.kindRawValue == AttachmentKind.file.rawValue else {
            throw EverlyError.persistenceFailed
        }
        guard try DocumentAttachmentRecord.find(id: extraction.attachmentID, in: context) != nil else {
            throw EverlyError.persistenceFailed
        }
        do {
            let now = Date.now
            if let index = try DocumentIndexRecord.find(id: extraction.attachmentID, in: context) {
                context.deleteTracked(index)
            }
            if let existing = try DocumentExtractionRecord.find(id: extraction.attachmentID, in: context) {
                context.deleteTracked(existing)
            }
            context.insert(DocumentExtractionRecord(extraction: extraction, savedAt: now))
            try context.save()
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }

    func save(
        message: EverlyMessage,
        attachments: [EverlyAttachment],
        documents: [DocumentAttachmentMetadata],
        marksRead: Bool
    ) throws -> EverlyConversation {
        try save(message: message, attachments: attachments, documents: documents, marksRead: marksRead, event: nil)
    }

    private func save(
        message: EverlyMessage, attachments: [EverlyAttachment], documents: [DocumentAttachmentMetadata],
        marksRead: Bool, event: ChatEvent?
    ) throws -> EverlyConversation {
        let attachmentIDs = Set(attachments.map(\.id))
        let files = attachments.filter { $0.kind == .file }
        let documentIDs = Set(documents.map(\.id))
        guard attachmentIDs.count == attachments.count,
              Set(message.attachmentIDs) == attachmentIDs,
              message.attachmentIDs.count == attachmentIDs.count,
              documentIDs.count == documents.count,
              documentIDs == Set(files.map(\.id)),
              files.count <= DocumentAttachmentLimits.maximumPerMessage,
              files.allSatisfy({
                  DocumentAttachmentLimits.isOriginalPath($0.relativePath) && $0.transcript == nil
                      && $0.byteCount > 0 && $0.byteCount <= Int64(DocumentAttachmentLimits.maximumBytes)
              }),
              documents.allSatisfy({
                  $0.hasValidFilename && $0.dataVersion == DocumentAttachmentMetadata.currentDataVersion
                      && $0.createdAt == $0.updatedAt && $0.createdAt.timeIntervalSinceReferenceDate.isFinite
              }),
              documents.isEmpty || message.role == .user else {
            throw EverlyError.persistenceFailed
        }
        guard let conversation = try conversationRecord(id: message.conversationID),
              try messageRecord(id: message.id) == nil else {
            throw EverlyError.persistenceFailed
        }
        do {
            for attachment in attachments {
                guard try attachmentRecord(id: attachment.id) == nil,
                      attachment.messageID == message.id, attachment.momentID == nil else {
                    throw EverlyError.persistenceFailed
                }
                context.insert(AttachmentRecord(attachment: attachment))
            }
            for document in documents {
                guard try DocumentAttachmentRecord.find(id: document.id, in: context) == nil else {
                    throw EverlyError.persistenceFailed
                }
                context.insert(DocumentAttachmentRecord(document))
            }
            context.insert(MessageRecord(message: message))
            GroupMessageAudienceRecord.insert(for: message, in: conversation, context: context)
            if let event {
                guard try ChatEventRecord.find(messageIDs: [message.id], in: context).isEmpty else {
                    throw EverlyError.persistenceFailed
                }
                context.insert(ChatEventRecord(event: event, message: message))
            }
            conversation.updatedAt = message.updatedAt
            if marksRead { conversation.lastReadAt = message.updatedAt }
            try context.save()
            return conversation.domainModel
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }

    func append(attachment: EverlyAttachment, to messageID: String) throws -> EverlyMessage {
        guard let message = try messageRecord(id: messageID),
              try attachmentRecord(id: attachment.id) == nil,
              attachment.messageID == messageID, attachment.momentID == nil, attachment.kind != .file,
              !message.attachmentIDs.contains(attachment.id) else {
            throw EverlyError.persistenceFailed
        }
        do {
            context.insert(AttachmentRecord(attachment: attachment))
            message.attachmentIDs.append(attachment.id)
            message.updatedAt = max(message.updatedAt, attachment.createdAt)
            try context.save()
            return message.domainModel
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }

    private func conversationRecord(id: String) throws -> ConversationRecord? {
        var descriptor = FetchDescriptor<ConversationRecord>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func messageRecord(id: String) throws -> MessageRecord? {
        var descriptor = FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func attachmentRecord(id: String) throws -> AttachmentRecord? {
        var descriptor = FetchDescriptor<AttachmentRecord>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}

@MainActor
final class SwiftDataMemoryRepository: MemoryRepository {
    /// Retrieval scans stay bounded; deeper history needs the semantic index.
    private static let memorySearchScanLimit = 1_000
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func fetchMemories(characterID: String?) throws -> [EverlyMemory] {
        let descriptor = FetchDescriptor<MemoryRecord>(
            sortBy: [SortDescriptor(\MemoryRecord.updatedAt, order: .reverse)]
        )
        let records = try context.fetch(descriptor)
            .filter { characterID == nil || $0.characterID == characterID }
        return try attachMetadata(records)
    }

    /// Bounded retrieval for prompt assembly and future user-visible search.
    /// Internal memories stay inaccessible to any browsing surface; callers
    /// must keep results out of UI lists.
    func searchMemories(
        characterID: String,
        keyword: String?,
        kinds: Set<MemoryKind>?,
        since: Date?,
        limit: Int
    ) throws -> [EverlyMemory] {
        var descriptor = FetchDescriptor<MemoryRecord>(
            predicate: #Predicate { $0.characterID == characterID },
            sortBy: [SortDescriptor(\MemoryRecord.updatedAt, order: .reverse)]
        )
        descriptor.fetchLimit = Self.memorySearchScanLimit
        let trimmed = keyword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let records = try context.fetch(descriptor)
            .filter { kinds?.contains(MemoryKind(rawValue: $0.kindRawValue) ?? .event) ?? true }
            .filter { record in
                guard let since else { return true }
                return record.updatedAt >= since
            }
            .filter { record in
                guard !trimmed.isEmpty else { return true }
                return record.title.localizedCaseInsensitiveContains(trimmed)
                    || record.detail.localizedCaseInsensitiveContains(trimmed)
            }
            .prefix(max(0, limit))
        return try attachMetadata(Array(records))
    }

    func save(_ memory: EverlyMemory) throws {
        if let existing = try memoryRecord(id: memory.id) {
            existing.characterID = memory.characterID
            existing.conversationID = memory.conversationID
            existing.kindRawValue = memory.kind.rawValue
            existing.title = memory.title
            existing.detail = memory.detail
            existing.occurredAt = memory.occurredAt
            existing.updatedAt = memory.updatedAt
        } else {
            context.insert(MemoryRecord(memory: memory))
        }
        try upsertMetadata(for: memory)
        try MemoryProvenanceRecord.replace(memoryID: memory.id, with: nil, in: context)
        try RepositoryPersistence.save(context)
    }

    /// Metadata lives in its own V9 record keyed by the stable memory ID;
    /// missing metadata reads as the most restrictive default instead of
    /// fabricating values for rows created before Schema V9.
    private func upsertMetadata(for memory: EverlyMemory) throws {
        if let existing = try metadataRecord(memoryID: memory.id) {
            existing.sourceRawValue = memory.source.rawValue
            existing.importance = memory.importance
            existing.visibilityRawValue = memory.visibility.rawValue
            existing.updatedAt = memory.updatedAt
        } else {
            context.insert(MemoryMetadataRecord(
                memoryID: memory.id,
                characterID: memory.characterID,
                source: memory.source,
                importance: memory.importance,
                visibility: memory.visibility,
                updatedAt: memory.updatedAt
            ))
        }
    }

    private func metadataRecord(memoryID: String) throws -> MemoryMetadataRecord? {
        var descriptor = FetchDescriptor<MemoryMetadataRecord>(
            predicate: #Predicate { $0.memoryID == memoryID }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func metadataByMemoryID(_ ids: Set<String>) throws -> [String: MemoryMetadataRecord] {
        guard !ids.isEmpty else { return [:] }
        var result: [String: MemoryMetadataRecord] = [:]
        for record in try context.fetch(FetchDescriptor<MemoryMetadataRecord>()) where ids.contains(record.memoryID) {
            result[record.memoryID] = record
        }
        return result
    }

    private func attachMetadata(_ records: [MemoryRecord]) throws -> [EverlyMemory] {
        let metadata = try metadataByMemoryID(Set(records.map(\.id)))
        return records.map { record in
            var memory = record.domainModel
            if let meta = metadata[record.id] {
                memory.source = MemorySource(rawValue: meta.sourceRawValue) ?? .conversation
                memory.importance = min(3, max(0, meta.importance))
                memory.visibility = MemoryVisibility(rawValue: meta.visibilityRawValue) ?? .internalOnly
            }
            return memory
        }
    }

    func deleteMemory(id: String) throws {
        guard let existing = try memoryRecord(id: id) else { return }
        context.deleteTracked(existing)
        try SwiftDataMemoryMetadataCleanup.deleteMetadata(memoryIDs: [id], in: context)
        try RepositoryPersistence.save(context)
    }

    func fetchRelationship(characterID: String) throws -> EverlyRelationship? {
        var descriptor = FetchDescriptor<RelationshipRecord>(
            predicate: #Predicate { $0.characterID == characterID }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first?.domainModel
    }

    func save(_ relationship: EverlyRelationship) throws {
        let characterID = relationship.characterID
        var descriptor = FetchDescriptor<RelationshipRecord>(
            predicate: #Predicate { $0.characterID == characterID }
        )
        descriptor.fetchLimit = 1
        if let existing = try context.fetch(descriptor).first {
            existing.characterID = relationship.characterID
            existing.stageRawValue = relationship.stage.rawValue
            existing.closeness = relationship.closeness
            existing.updatedAt = relationship.updatedAt
        } else {
            context.insert(RelationshipRecord(relationship: relationship))
        }
        try RepositoryPersistence.save(context)
    }

    func fetchGroups() throws -> [EverlyRelationshipGroup] {
        let descriptor = FetchDescriptor<RelationshipGroupRecord>(
            sortBy: [SortDescriptor(\RelationshipGroupRecord.createdAt)]
        )
        return try context.fetch(descriptor).map(\.domainModel)
    }

    func save(_ group: EverlyRelationshipGroup) throws {
        let groupID = group.id
        var descriptor = FetchDescriptor<RelationshipGroupRecord>(
            predicate: #Predicate { $0.id == groupID }
        )
        descriptor.fetchLimit = 1
        if let existing = try context.fetch(descriptor).first {
            existing.title = group.title
            existing.characterIDs = group.characterIDs
            existing.updatedAt = group.updatedAt
        } else {
            context.insert(RelationshipGroupRecord(group: group))
        }
        try RepositoryPersistence.save(context)
    }

    func deleteGroup(id: String) throws {
        var descriptor = FetchDescriptor<RelationshipGroupRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        guard let existing = try context.fetch(descriptor).first else { return }
        context.deleteTracked(existing)
        try RepositoryPersistence.save(context)
    }

    private func memoryRecord(id: String) throws -> MemoryRecord? {
        var descriptor = FetchDescriptor<MemoryRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}

/// Applies summary, memory, and relationship changes with one SwiftData save.
@MainActor
final class SwiftDataConversationInsightMutationRepository: ConversationInsightMutationRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    @discardableResult
    func apply(_ mutation: ConversationInsightMutation) throws -> Bool {
        do {
            for id in mutation.memoryIDsToDelete {
                if let record = try memoryRecord(id: id) {
                    context.deleteTracked(record)
                }
            }
            try SwiftDataMemoryMetadataCleanup.deleteMetadata(memoryIDs: mutation.memoryIDsToDelete, in: context)
            for memory in mutation.memoriesToSave {
                try upsert(memory)
                let evidence = memory.source == .userEntry || memory.conversationID == nil
                    ? nil : mutation.memoryProvenance
                try MemoryProvenanceRecord.replace(memoryID: memory.id, with: evidence, in: context)
            }
            let recordedGrowth = try mutation.growth.map(recordGrowth) ?? false
            if let digest = mutation.digestToSave {
                try upsert(digest)
            }
            let changed = recordedGrowth || !mutation.memoryIDsToDelete.isEmpty
                || !mutation.memoriesToSave.isEmpty || mutation.digestToSave != nil
            if changed { try RepositoryPersistence.save(context) }
            return changed
        } catch {
            context.rollback()
            if error is EverlyError { throw error }
            throw EverlyError.persistenceFailed
        }
    }

    private func upsert(_ memory: EverlyMemory) throws {
        if let existing = try memoryRecord(id: memory.id) {
            existing.characterID = memory.characterID
            existing.conversationID = memory.conversationID
            existing.kindRawValue = memory.kind.rawValue
            existing.title = memory.title
            existing.detail = memory.detail
            existing.occurredAt = memory.occurredAt
            existing.updatedAt = memory.updatedAt
        } else {
            context.insert(MemoryRecord(memory: memory))
        }
        if let metadata = try metadataRecord(memoryID: memory.id) {
            metadata.sourceRawValue = memory.source.rawValue
            metadata.importance = memory.importance
            metadata.visibilityRawValue = memory.visibility.rawValue
            metadata.updatedAt = memory.updatedAt
        } else {
            context.insert(MemoryMetadataRecord(
                memoryID: memory.id,
                characterID: memory.characterID,
                source: memory.source,
                importance: memory.importance,
                visibility: memory.visibility,
                updatedAt: memory.updatedAt
            ))
        }
    }

    private func metadataRecord(memoryID: String) throws -> MemoryMetadataRecord? {
        var descriptor = FetchDescriptor<MemoryMetadataRecord>(
            predicate: #Predicate { $0.memoryID == memoryID }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func recordGrowth(_ mutation: ConversationGrowthMutation) throws -> Bool {
        let characterID = mutation.state.characterID
        let relationships = SwiftDataConfirmedRelationshipRepository(context: context)
        let conversationID = mutation.conversationID
        let liveState = try relationships.state(characterID: characterID)
        guard liveState == mutation.state, liveState.availability == .active,
              let role = try context.fetch(FetchDescriptor<CharacterRecord>(
                predicate: #Predicate { $0.id == characterID }
              )).first, !role.isArchived,
              let conversation = try context.fetch(FetchDescriptor<ConversationRecord>(
                predicate: #Predicate { $0.id == conversationID }
              )).first, conversation.kindRawValue == EverlyConversationKind.direct.rawValue,
              conversation.participantIDs == [characterID] else { return false }

        let resumedAt = try relationships.latestEvent(characterID: characterID, kind: .resumed)?.occurredAt
        var insertedIDs: Set<String> = []
        for observation in mutation.observations.prefix(ConversationGrowthMutation.maximumObservations) {
            let id = observation.messageID
            let quote = observation.quote.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let signal = RelationshipGrowthSignal(rawValue: observation.signal),
                  !quote.isEmpty, quote.count <= ConversationGrowthMutation.maximumQuoteCharacters,
                  !insertedIDs.contains(id),
                  let source = try context.fetch(FetchDescriptor<MessageRecord>(
                    predicate: #Predicate { $0.id == id && $0.conversationID == conversationID }
                  )).first,
                  source.roleRawValue == ChatRole.user.rawValue,
                  source.statusRawValue == MessageStatus.sent.rawValue,
                  source.senderID == EverlyUserProfile.currentUserID,
                  resumedAt.map({ source.createdAt > $0 }) ?? true,
                  source.text.range(of: quote, options: .literal) != nil,
                  try context.fetchCount(FetchDescriptor<RelationshipGrowthRecord>(
                    predicate: #Predicate { $0.messageID == id }
                  )) == 0 else { continue }
            context.insert(RelationshipGrowthRecord(message: source, characterID: characterID, signal: signal))
            insertedIDs.insert(id)
        }
        return !insertedIDs.isEmpty
    }

    private func upsert(_ digest: ConversationDigest) throws {
        if let existing = try digestRecord(id: digest.id) {
            existing.conversationID = digest.conversationID
            existing.text = digest.text
            existing.coveredUntil = digest.coveredUntil
        } else {
            context.insert(ConversationDigestRecord(digest: digest))
        }
    }

    private func memoryRecord(id: String) throws -> MemoryRecord? {
        var descriptor = FetchDescriptor<MemoryRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func digestRecord(id: String) throws -> ConversationDigestRecord? {
        var descriptor = FetchDescriptor<ConversationDigestRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}

@MainActor
final class SwiftDataMomentRepository: MomentRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func fetchMoments() throws -> [EverlyMoment] {
        let descriptor = FetchDescriptor<MomentRecord>(
            sortBy: [SortDescriptor(\MomentRecord.createdAt, order: .reverse), SortDescriptor(\MomentRecord.id)]
        )
        let metadata = try context.fetch(FetchDescriptor<MomentMetadataRecord>())
        let metadataByMoment = Dictionary(uniqueKeysWithValues: metadata.map { ($0.momentID, $0) })
        return try context.fetch(descriptor).map { row in
            var moment = row.domainModel
            metadataByMoment[row.id]?.apply(to: &moment)
            return moment
        }
    }

    func moment(id: String) throws -> EverlyMoment? {
        guard var moment = try momentRecord(id: id)?.domainModel else { return nil }
        try MomentMetadataRecord.find(momentID: id, in: context)?.apply(to: &moment)
        return moment
    }

    func save(_ moment: EverlyMoment) throws {
        let existing = try momentRecord(id: moment.id)
        try MomentMetadataRecord.stage(for: moment, in: context)
        if let existing {
            if existing.authorID != moment.authorID || existing.text != moment.text
                || existing.visibilityRawValue != moment.visibility.rawValue
                || existing.city != moment.city || existing.mood != moment.mood {
                try VisibleContentVectorRecord.delete(momentIDs: [moment.id], in: context)
            }
            existing.authorID = moment.authorID
            existing.text = moment.text
            existing.visibilityRawValue = moment.visibility.rawValue
            existing.city = moment.city
            existing.mood = moment.mood
            existing.imageAttachmentIDs = moment.imageAttachmentIDs
            existing.isGenerated = moment.isGenerated
            existing.updatedAt = moment.updatedAt
        } else {
            context.insert(MomentRecord(moment: moment))
        }
        try RepositoryPersistence.save(context)
    }

    func deleteMoment(id: String) throws {
        try VisibleContentVectorRecord.delete(momentIDs: [id], in: context)
        try MomentMetadataRecord.delete(momentIDs: [id], in: context)
        try SwiftDataMomentEffects.clear(momentIDs: [id], in: context)
        var momentDescriptor = FetchDescriptor<MomentRecord>(predicate: #Predicate { $0.id == id })
        momentDescriptor.fetchLimit = 1
        if let moment = try context.fetch(momentDescriptor).first {
            context.deleteTracked(moment)
        }

        let comments = try context.fetch(FetchDescriptor<MomentCommentRecord>(
            predicate: #Predicate { $0.momentID == id }
        ))
        comments.forEach(context.deleteTracked)

        let reactions = try context.fetch(FetchDescriptor<MomentReactionRecord>(
            predicate: #Predicate { $0.momentID == id }
        ))
        reactions.forEach(context.deleteTracked)
        try RepositoryPersistence.save(context)
    }

    func fetchComments(momentID: String) throws -> [EverlyMomentComment] {
        let descriptor = FetchDescriptor<MomentCommentRecord>(
            predicate: #Predicate { $0.momentID == momentID },
            sortBy: [SortDescriptor(\MomentCommentRecord.createdAt)]
        )
        return try context.fetch(descriptor).map(\.domainModel)
    }

    func save(_ comment: EverlyMomentComment) throws {
        let momentID = comment.momentID
        guard let moment = try momentRecord(id: momentID) else { throw EverlyError.itemNotFound }
        if let parentID = comment.replyingToCommentID {
            var query = FetchDescriptor<MomentCommentRecord>(
                predicate: #Predicate { $0.id == parentID && $0.momentID == momentID }
            )
            query.fetchLimit = 1
            guard let parent = try context.fetch(query).first, parent.replyingToCommentID == nil,
                  comment.replyingToAuthorID == parent.authorID else {
                throw EverlyError.invalidInput(AppLocalization.string("动态只支持一级回复。"))
            }
        }
        do {
            context.insert(MomentCommentRecord(comment: comment))
            if comment.authorID == EverlyUserProfile.currentUserID {
                try SwiftDataMomentEffects.apply(to: moment, comments: [comment], likes: [], in: context)
            }
            try RepositoryPersistence.save(context)
        } catch {
            context.rollback()
            throw error
        }
    }

    func fetchReactions(momentID: String) throws -> [EverlyMomentReaction] {
        let descriptor = FetchDescriptor<MomentReactionRecord>(
            predicate: #Predicate { $0.momentID == momentID },
            sortBy: [SortDescriptor(\MomentReactionRecord.createdAt)]
        )
        return try context.fetch(descriptor).map(\.domainModel)
    }

    func save(_ reaction: EverlyMomentReaction) throws {
        context.insert(MomentReactionRecord(reaction: reaction))
        try RepositoryPersistence.save(context)
    }

    func deleteReaction(id: String) throws {
        var descriptor = FetchDescriptor<MomentReactionRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        guard let existing = try context.fetch(descriptor).first else { return }
        if existing.actorID == EverlyUserProfile.currentUserID
            && existing.kindRawValue == SocialReactionKind.bookmark.rawValue {
            try VisibleContentVectorRecord.delete(momentIDs: [existing.momentID], in: context)
        }
        context.deleteTracked(existing)
        try RepositoryPersistence.save(context)
    }

    private func momentRecord(id: String) throws -> MomentRecord? {
        var descriptor = FetchDescriptor<MomentRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}

@MainActor
final class SwiftDataMomentMutationRepository: MomentMutationRepository {
    private let context: ModelContext
    private let workTracker: SwiftDataLocalWorkTracker

    init(context: ModelContext, workTracker: SwiftDataLocalWorkTracker) {
        self.context = context
        self.workTracker = workTracker
    }

    func save(moment: EverlyMoment, attachments: [EverlyAttachment]) throws {
        guard Set(moment.imageAttachmentIDs) == Set(attachments.map(\.id)),
              attachments.allSatisfy({ attachment in
                  attachment.kind == .image
                      && attachment.momentID == moment.id
                      && attachment.messageID == nil
              }) else {
            throw EverlyError.persistenceFailed
        }
        do {
            try MomentMetadataRecord.stage(for: moment, in: context)
            context.insert(MomentRecord(moment: moment))
            attachments.forEach { context.insert(AttachmentRecord(attachment: $0)) }
            try RepositoryPersistence.save(context)
        } catch {
            context.rollback()
            throw error
        }
    }

    func commit(_ delivery: GeneratedMomentDelivery) throws {
        let occurrence = delivery.lease.occurrence
        guard occurrence.kind == .momentPost,
              delivery.nextMomentAt > occurrence.dueAt,
              delivery.moment.authorID == occurrence.scopeID,
              delivery.moment.isGenerated else {
            throw EverlyError.itemNotFound
        }
        guard Set(delivery.moment.imageAttachmentIDs) == Set(delivery.attachments.map(\.id)),
              delivery.attachments.count <= 1,
              delivery.attachments.allSatisfy({ attachment in
                  attachment.kind == .image
                      && attachment.momentID == delivery.moment.id
                      && attachment.messageID == nil
              }) else {
            throw EverlyError.persistenceFailed
        }
        try workTracker.complete(delivery.lease, at: delivery.moment.createdAt) {
            guard let character = try characterRecord(id: occurrence.scopeID),
                  !character.isArchived,
                  character.momentsEnabled,
                  character.nextMomentAt == occurrence.dueAt else {
                throw EverlyError.itemNotFound
            }
            character.nextMomentAt = delivery.nextMomentAt
            try MomentMetadataRecord.stage(for: delivery.moment, in: context)
            context.insert(MomentRecord(moment: delivery.moment))
            delivery.attachments.forEach { context.insert(AttachmentRecord(attachment: $0)) }
        }
    }

    func save(_ interaction: MomentInteractionMutation) throws {
        let momentID = interaction.momentID
        guard let moment = try momentRecord(id: momentID),
              interaction.comments.allSatisfy({ $0.momentID == momentID }),
              interaction.reactions.allSatisfy({ $0.momentID == momentID }) else {
            throw EverlyError.itemNotFound
        }
        let existingComments = try context.fetch(FetchDescriptor<MomentCommentRecord>(
            predicate: #Predicate { $0.momentID == momentID }
        ))
        let existingReactions = try context.fetch(FetchDescriptor<MomentReactionRecord>(
            predicate: #Predicate { $0.momentID == momentID }
        ))
        let existingCommentIDs = Set(existingComments.map(\.id))
        let existingReactionIDs = Set(existingReactions.map(\.id))
        let parentAuthors = Dictionary(uniqueKeysWithValues: existingComments
            .filter { $0.replyingToCommentID == nil }.map { ($0.id, $0.authorID) })
        guard interaction.comments.allSatisfy({ comment in
            guard let parentID = comment.replyingToCommentID else { return comment.replyingToAuthorID == nil }
            guard let author = parentAuthors[parentID] else { return false }
            return comment.replyingToAuthorID == author
        }) else { throw EverlyError.invalidInput(AppLocalization.string("动态只支持一级回复。")) }
        guard interaction.comments.allSatisfy({ !existingCommentIDs.contains($0.id) }),
              interaction.reactions.allSatisfy({ !existingReactionIDs.contains($0.id) }) else {
            throw EverlyError.persistenceFailed
        }
        let existingAIActionCount = existingComments.filter {
            $0.authorID != EverlyUserProfile.currentUserID
        }.count + existingReactions.filter {
            $0.actorID != EverlyUserProfile.currentUserID
                && $0.kindRawValue == SocialReactionKind.like.rawValue
        }.count
        let incomingAIActionCount = interaction.comments.filter {
            $0.authorID != EverlyUserProfile.currentUserID
        }.count + interaction.reactions.filter {
            $0.actorID != EverlyUserProfile.currentUserID && $0.kind == .like
        }.count
        guard existingAIActionCount + incomingAIActionCount <= MomentLimits.maximumCharacterActions else {
            throw EverlyError.invalidInput(
                AppLocalization.string("该动态的角色互动已达到上限。")
            )
        }
        do {
            interaction.comments.forEach { context.insert(MomentCommentRecord(comment: $0)) }
            interaction.reactions.forEach { context.insert(MomentReactionRecord(reaction: $0)) }
            try SwiftDataMomentEffects.apply(
                to: moment, comments: interaction.comments, likes: interaction.reactions, in: context
            )
            try RepositoryPersistence.save(context)
        } catch {
            context.rollback()
            throw error
        }
    }

    func attachGeneratedImage(_ attachment: EverlyAttachment, to snapshot: EverlyMoment, at date: Date) throws {
        guard snapshot.isGenerated, snapshot.imageAttachmentIDs.isEmpty, snapshot.pendingImagePrompt != nil,
              attachment.kind == .image, attachment.momentID == snapshot.id, attachment.messageID == nil,
              let record = try momentRecord(id: snapshot.id),
              let metadata = try MomentMetadataRecord.find(momentID: snapshot.id, in: context),
              let author = try characterRecord(id: snapshot.authorID), !author.isArchived else {
            throw EverlyError.itemNotFound
        }
        var current = record.domainModel
        metadata.apply(to: &current)
        guard current == snapshot else { throw CancellationError() }
        do {
            record.imageAttachmentIDs = [attachment.id]
            record.updatedAt = max(record.updatedAt, date)
            var updated = current
            updated.pendingImagePrompt = nil
            try MomentMetadataRecord.stage(for: updated, in: context)
            context.insert(AttachmentRecord(attachment: attachment))
            try RepositoryPersistence.save(context)
        } catch {
            context.rollback()
            throw error
        }
    }

    private func characterRecord(id: String) throws -> CharacterRecord? {
        var descriptor = FetchDescriptor<CharacterRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func momentRecord(id: String) throws -> MomentRecord? {
        var descriptor = FetchDescriptor<MomentRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}

@MainActor
final class SwiftDataProfileRepository: ProfileRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func fetchProfile() throws -> EverlyUserProfile {
        let profileID = EverlyUserProfile.currentUserID
        var descriptor = FetchDescriptor<UserProfileRecord>(
            predicate: #Predicate { $0.id == profileID }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first?.domainModel ?? .empty
    }

    func save(_ profile: EverlyUserProfile) throws {
        let profileID = profile.id
        var descriptor = FetchDescriptor<UserProfileRecord>(
            predicate: #Predicate { $0.id == profileID }
        )
        descriptor.fetchLimit = 1
        if let existing = try context.fetch(descriptor).first {
            existing.nickname = profile.nickname
            existing.preferredAddress = profile.preferredAddress
            existing.relationshipPace = profile.relationshipPace
            existing.interests = profile.interests
            existing.avatarPath = profile.avatarPath
            existing.updatedAt = profile.updatedAt
        } else {
            context.insert(UserProfileRecord(profile: profile))
        }
        try RepositoryPersistence.save(context)
    }

    func fetchSettings() throws -> EverlyAppSettings {
        let settingsID = EverlyAppSettings.singletonID
        var descriptor = FetchDescriptor<AppSettingsRecord>(
            predicate: #Predicate { $0.id == settingsID }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first?.domainModel ?? .defaults
    }

    func save(_ settings: EverlyAppSettings) throws {
        let settingsID = settings.id
        var descriptor = FetchDescriptor<AppSettingsRecord>(
            predicate: #Predicate { $0.id == settingsID }
        )
        descriptor.fetchLimit = 1
        if let existing = try context.fetch(descriptor).first {
            existing.autoplayVoice = settings.autoplayVoice
            existing.showsTranscription = settings.showsTranscription
            existing.downloadsOnCellular = settings.downloadsOnCellular
            existing.locationEnabled = settings.locationEnabled
            existing.weatherEnabled = settings.weatherEnabled
            existing.calendarEnabled = settings.calendarEnabled
            existing.healthEnabled = settings.healthEnabled
            existing.updatedAt = settings.updatedAt
        } else {
            context.insert(AppSettingsRecord(settings: settings))
        }
        try RepositoryPersistence.save(context)
    }
}

@MainActor
final class SwiftDataModelConfigurationRepository: ModelConfigurationRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func fetchConfigurations() throws -> [ModelServiceConfiguration] {
        let descriptor = FetchDescriptor<ModelConfigurationRecord>(
            sortBy: [SortDescriptor(\ModelConfigurationRecord.capabilityRawValue)]
        )
        return try context.fetch(descriptor).compactMap(\.domainModel)
    }

    func save(_ configuration: ModelServiceConfiguration) throws {
        let rawValue = configuration.capability.rawValue
        var descriptor = FetchDescriptor<ModelConfigurationRecord>(
            predicate: #Predicate { $0.capabilityRawValue == rawValue }
        )
        descriptor.fetchLimit = 1
        if let existing = try context.fetch(descriptor).first {
            existing.baseURL = configuration.baseURL
            existing.apiKey = configuration.apiKey
            existing.modelName = configuration.modelName
            existing.isEnabled = configuration.isEnabled
            existing.followsChatConfiguration = configuration.followsChatConfiguration
            existing.updatedAt = configuration.updatedAt
        } else {
            context.insert(ModelConfigurationRecord(configuration: configuration))
        }
        try RepositoryPersistence.save(context)
    }

    func deleteConfiguration(capability: ModelCapability) throws {
        let rawValue = capability.rawValue
        var descriptor = FetchDescriptor<ModelConfigurationRecord>(
            predicate: #Predicate { $0.capabilityRawValue == rawValue }
        )
        descriptor.fetchLimit = 1
        guard let existing = try context.fetch(descriptor).first else { return }
        context.deleteTracked(existing)
        try RepositoryPersistence.save(context)
    }

    func deleteAllConfigurations() throws {
        let records = try context.fetch(FetchDescriptor<ModelConfigurationRecord>())
        records.forEach(context.deleteTracked)
        try RepositoryPersistence.save(context)
    }
}

/// Owns cross-domain deletion so record updates and cascades share one save boundary.
@MainActor
final class SwiftDataLocalDataRepository: LocalDataRepository {
    private enum RecordEstimate {
        static let conversation: Int64 = 512
        static let message: Int64 = 1_024
        static let chatExcerpt: Int64 = 256
        static let chatEvent: Int64 = 192
        static let digest: Int64 = 1_024
        static let memory: Int64 = 768
        static let relationship: Int64 = 256
        static let group: Int64 = 384
        static let moment: Int64 = 768
        static let comment: Int64 = 512
        static let reaction: Int64 = 128
        static let character: Int64 = 1_024
        static let profile: Int64 = 512
        static let settings: Int64 = 256
        static let modelConfiguration: Int64 = 512
        static let localWork: Int64 = 512
        static let document: Int64 = 384
        static let documentExtraction: Int64 = 512
        static let documentIndex: Int64 = 256
        static let memoryMetadata: Int64 = 128
        static let memoryProvenance: Int64 = 128
        static let groupAudience: Int64 = 128
        static let characterLock: Int64 = 128
        static let characterIdentity: Int64 = 128
        static let confirmedRelationship: Int64 = 128
        static let relationshipProposal: Int64 = 192
        static let relationshipEvent: Int64 = 192
        static let growthObservation: Int64 = 256
        static let characterEmotion: Int64 = 256
        static let characterLifeEvent: Int64 = 768
        static let characterSocialBond: Int64 = 256
        static let characterSocialEvent: Int64 = 768
        static let keepsakeReference: Int64 = 512
        static let resourceUsageTally: Int64 = 192
    }

    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func usageEstimate() throws -> LocalDataUsage {
        let conversations = try context.fetch(FetchDescriptor<ConversationRecord>())
        let messages = try context.fetch(FetchDescriptor<MessageRecord>())
        let eventCount = try context.fetchCount(FetchDescriptor<ChatEventRecord>())
        let digests = try context.fetch(FetchDescriptor<ConversationDigestRecord>())
        let memories = try context.fetch(FetchDescriptor<MemoryRecord>())
        let relationships = try context.fetch(FetchDescriptor<RelationshipRecord>())
        let groups = try context.fetch(FetchDescriptor<RelationshipGroupRecord>())
        let moments = try context.fetch(FetchDescriptor<MomentRecord>())
        let comments = try context.fetch(FetchDescriptor<MomentCommentRecord>())
        let reactions = try context.fetch(FetchDescriptor<MomentReactionRecord>())
        let characters = try context.fetch(FetchDescriptor<CharacterRecord>())
        let profiles = try context.fetch(FetchDescriptor<UserProfileRecord>())
        let settings = try context.fetch(FetchDescriptor<AppSettingsRecord>())
        let configurations = try context.fetch(FetchDescriptor<ModelConfigurationRecord>())
        let workCount = try context.fetchCount(FetchDescriptor<LocalWorkRecord>())
        let documentCount = try context.fetchCount(FetchDescriptor<DocumentAttachmentRecord>())
        let extractionCount = try context.fetchCount(FetchDescriptor<DocumentExtractionRecord>())
        var indexQuery = FetchDescriptor<DocumentIndexRecord>()
        indexQuery.propertiesToFetch = [\.payloadByteCount]
        let indexBytes = try context.fetch(indexQuery).reduce(Int64.zero) {
            $0 + RecordEstimate.documentIndex + Int64(max(0, $1.payloadByteCount))
        }
        var visibleIndexQuery = FetchDescriptor<VisibleContentVectorRecord>()
        visibleIndexQuery.propertiesToFetch = [\.isMoment, \.payloadByteCount]
        var chatVectorBytes: Int64 = 0
        var momentVectorBytes: Int64 = 0
        for row in try context.fetch(visibleIndexQuery) {
            let bytes = RecordEstimate.documentIndex + Int64(max(0, row.payloadByteCount))
            if row.isMoment { momentVectorBytes += bytes } else { chatVectorBytes += bytes }
        }
        let characterLockCount = try context.fetchCount(FetchDescriptor<CharacterLockRecord>())
        let identities = try context.fetch(FetchDescriptor<CharacterIdentityRecord>())
        let identityBytes = identities.reduce(Int64.zero) { $0 + RecordEstimate.characterIdentity + Int64($1.payload.count) }
        let confirmedRelationshipCount = try context.fetchCount(FetchDescriptor<ConfirmedRelationshipRecord>())
        let relationshipProposalCount = try context.fetchCount(FetchDescriptor<RelationshipProposalRecord>())
        let relationshipEventCount = try context.fetchCount(FetchDescriptor<RelationshipEventRecord>())
        let growthCount = try context.fetchCount(FetchDescriptor<RelationshipGrowthRecord>())
        let emotionCount = try context.fetchCount(FetchDescriptor<CharacterEmotionRecord>())
        let lifeEventCount = try context.fetchCount(FetchDescriptor<CharacterLifeEventRecord>())
        let socialBondCount = try context.fetchCount(FetchDescriptor<CharacterSocialBondRecord>())
        let socialEventCount = try context.fetchCount(FetchDescriptor<CharacterSocialEventRecord>())
        let keepsakeCount = try context.fetchCount(FetchDescriptor<KeepsakeReferenceRecord>())
        let usageTallyCount = try context.fetchCount(FetchDescriptor<ResourceUsageTallyRecord>())
        let memoryMetadataCount = try context.fetchCount(FetchDescriptor<MemoryMetadataRecord>())
        let chatExcerptCount = try context.fetchCount(FetchDescriptor<ChatExcerptRecord>())
        let audienceBytes = try context.fetch(FetchDescriptor<GroupMessageAudienceRecord>()).reduce(Int64.zero) { total, row in
            total + RecordEstimate.groupAudience + row.participantIDs.reduce(Int64.zero) { $0 + Int64($1.utf8.count) }
        }
        let provenance = try context.fetch(FetchDescriptor<MemoryProvenanceRecord>())
        let provenanceBytes = provenance.reduce(Int64.zero) { total, row in
            total + RecordEstimate.memoryProvenance + row.messageIDs.reduce(Int64.zero) { $0 + Int64($1.utf8.count) }
        }

        return LocalDataUsage(
            chats: Int64(conversations.count) * RecordEstimate.conversation
                + Int64(messages.count) * RecordEstimate.message
                + Int64(eventCount) * RecordEstimate.chatEvent
                + Int64(chatExcerptCount) * RecordEstimate.chatExcerpt
                + audienceBytes
                + chatVectorBytes
                + Int64(digests.count) * RecordEstimate.digest,
            memories: Int64(memories.count) * RecordEstimate.memory
                + Int64(memoryMetadataCount) * RecordEstimate.memoryMetadata
                + provenanceBytes
                + Int64(relationships.count) * RecordEstimate.relationship
                + Int64(groups.count) * RecordEstimate.group
                + Int64(confirmedRelationshipCount) * RecordEstimate.confirmedRelationship
                + Int64(relationshipProposalCount) * RecordEstimate.relationshipProposal
                + Int64(relationshipEventCount) * RecordEstimate.relationshipEvent
                + Int64(growthCount) * RecordEstimate.growthObservation
                + Int64(emotionCount) * RecordEstimate.characterEmotion
                + Int64(lifeEventCount) * RecordEstimate.characterLifeEvent
                + Int64(socialBondCount) * RecordEstimate.characterSocialBond
                + Int64(socialEventCount) * RecordEstimate.characterSocialEvent,
            moments: Int64(moments.count) * RecordEstimate.moment
                + Int64(comments.count) * RecordEstimate.comment
                + Int64(reactions.count) * RecordEstimate.reaction
                + Int64(keepsakeCount) * RecordEstimate.keepsakeReference + momentVectorBytes,
            images: 0,
            audio: 0,
            other: Int64(characters.count) * RecordEstimate.character
                + Int64(profiles.count) * RecordEstimate.profile
                + Int64(settings.count) * RecordEstimate.settings
                + Int64(configurations.count) * RecordEstimate.modelConfiguration
                + Int64(characterLockCount) * RecordEstimate.characterLock
                + identityBytes
                + Int64(workCount) * RecordEstimate.localWork
                + Int64(usageTallyCount) * RecordEstimate.resourceUsageTally,
            files: Int64(documentCount) * RecordEstimate.document
                + Int64(extractionCount) * RecordEstimate.documentExtraction
                + indexBytes
        )
    }

    func referencedMediaPaths() throws -> Set<String> {
        try SwiftDataMediaReferences(context: context).referencedPaths()
    }

    func makeDeletionPlan(
        categories: Set<LocalDataCategory>,
        deletesAllBusinessData: Bool
    ) throws -> LocalDataDeletionPlan {
        let effectiveCategories = deletesAllBusinessData
            ? Set(LocalDataCategory.allCases)
            : categories
        guard !effectiveCategories.isEmpty else {
            throw EverlyError.invalidInput(AppLocalization.string("请至少选择一个清理类别。"))
        }
        let records = try recordSnapshot()
        let attachments = targetedAttachments(
            records: records,
            categories: effectiveCategories,
            deletesAllBusinessData: deletesAllBusinessData
        )
        let removesAvatars = deletesAllBusinessData || effectiveCategories.contains(.images)
        let retained = try SwiftDataMediaReferences(context: context).referencedPaths(
            excludingAttachments: Set(attachments.map(\.id)),
            excludingCharacterAvatars: removesAvatars ? Set(records.characters.map(\.id)) : [],
            excludingProfileAvatars: removesAvatars ? Set(records.profiles.map(\.id)) : []
        )
        let candidates = SwiftDataMediaReferences.paths(of: attachments)
            .union(removesAvatars ? businessMediaPaths(records: records) : [])
        return LocalDataDeletionPlan(
            categories: effectiveCategories,
            deletesAllBusinessData: deletesAllBusinessData,
            mediaRelativePaths: SwiftDataMediaReferences.unreferenced(candidates, keeping: retained),
            recordFingerprint: try fingerprint(records: records, includesRelationships: effectiveCategories.contains(.memories))
        )
    }

    func apply(_ plan: LocalDataDeletionPlan) throws {
        do {
            let records = try recordSnapshot()
            guard try fingerprint(records: records, includesRelationships: plan.categories.contains(.memories))
                    == plan.recordFingerprint else {
                throw EverlyError.persistenceFailed
            }

            if plan.deletesAllBusinessData {
                try deleteAllBusinessRecords(records)
                try SwiftDataConfirmedRelationshipRepository(context: context).clear()
                try SwiftDataCharacterActivityRepository.clearActivity(characterID: nil, in: context)
                try SwiftDataResourceUsageRepository.clear(in: context)
                try context.fetch(FetchDescriptor<DocumentAttachmentRecord>()).forEach(context.deleteTracked)
                try context.fetch(FetchDescriptor<DocumentExtractionRecord>()).forEach(context.deleteTracked)
                try context.fetch(FetchDescriptor<DocumentIndexRecord>()).forEach(context.deleteTracked)
                try context.fetch(FetchDescriptor<VisibleContentVectorRecord>()).forEach(context.deleteTracked)
                try context.fetch(FetchDescriptor<CharacterLockRecord>()).forEach(context.deleteTracked)
                try context.fetch(FetchDescriptor<CharacterIdentityRecord>()).forEach(context.deleteTracked)
            } else {
                try deleteSelectedRecords(records, categories: plan.categories)
            }
            if plan.deletesAllBusinessData || plan.categories.contains(.chats) || plan.categories.contains(.moments) {
                let proactive = LocalWorkOccurrence.Kind.proactiveMessage.rawValue
                let momentPost = LocalWorkOccurrence.Kind.momentPost.rawValue
                let all = plan.deletesAllBusinessData
                let chats = plan.categories.contains(.chats)
                let moments = plan.categories.contains(.moments)
                let work = try context.fetch(FetchDescriptor<LocalWorkRecord>(
                    predicate: #Predicate { all || (chats && $0.kind == proactive) || (moments && $0.kind == momentPost) }
                ))
                work.forEach(context.deleteTracked)
            }
            try context.save()
        } catch let error as EverlyError {
            context.rollback()
            throw error
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }

    private func deleteSelectedRecords(
        _ records: RecordSnapshot,
        categories: Set<LocalDataCategory>
    ) throws {
        let deletesChats = categories.contains(.chats)
        let deletesMoments = categories.contains(.moments)
        let attachments = targetedAttachments(
            records: records,
            categories: categories,
            deletesAllBusinessData: false
        )
        let deletedAttachmentIDs = Set(attachments.map(\.id))
        if deletesChats || deletesMoments {
            let chat = deletesChats
            let moment = deletesMoments
            let query = FetchDescriptor<VisibleContentVectorRecord>(predicate: #Predicate {
                (chat && !$0.isMoment) || (moment && $0.isMoment)
            })
            try context.fetch(query).forEach(context.deleteTracked)
        }
        try VisibleContentVectorRecord.delete(attachmentIDs: Array(deletedAttachmentIDs), in: context)
        if deletesChats {
            try ChatExcerptRecord.removeAll(in: context)
            try KeepsakeReferenceRecord.removeAllChatReferences(in: context)
            try context.fetch(FetchDescriptor<ChatEventRecord>()).forEach(context.deleteTracked)
            try context.fetch(FetchDescriptor<GroupMessageAudienceRecord>()).forEach(context.deleteTracked)
            if !categories.contains(.memories) {
                try RelationshipGrowthRecord.clear(in: context)
                let chatIDs = Set(records.conversations.map(\.id)).union(records.messages.map(\.conversationID))
                let derived = records.memories.filter { $0.conversationID.map(chatIDs.contains) == true }
                try SwiftDataMemoryMetadataCleanup.deleteDerivedMemories(
                    derived, affectedMessages: [], includesEntireConversation: true, in: context
                )
            }
            records.conversations.forEach(context.deleteTracked)
            records.messages.forEach(context.deleteTracked)
            records.digests.forEach(context.deleteTracked)
        }
        if categories.contains(.memories) {
            try SwiftDataConfirmedRelationshipRepository(context: context).clear()
            try SwiftDataCharacterActivityRepository.clearActivity(characterID: nil, in: context)
            try SwiftDataMemoryMetadataCleanup.deleteMetadata(
                memoryIDs: Set(records.memories.map(\.id)), in: context
            )
            records.memories.forEach(context.deleteTracked)
            records.relationships.forEach(context.deleteTracked)
            records.groups.forEach(context.deleteTracked)
        }
        if categories.contains(.images) {
            for character in records.characters where character.avatarPath != nil {
                character.avatarPath = nil
                character.updatedAt = .now
            }
            for profile in records.profiles where profile.avatarPath != nil {
                profile.avatarPath = nil
                profile.updatedAt = .now
            }
        }
        if categories.contains(.moments) {
            try MomentMetadataRecord.delete(in: context)
            if !categories.contains(.memories) { try SwiftDataMomentEffects.clear(in: context) }
            records.moments.forEach(context.deleteTracked)
            records.comments.forEach(context.deleteTracked)
            records.reactions.forEach(context.deleteTracked)
            let chatPrefix = KeepsakeReferenceRecord.chatPrefix
            let nonChatKeepsakes = FetchDescriptor<KeepsakeReferenceRecord>(
                predicate: #Predicate { !$0.id.starts(with: chatPrefix) }
            )
            try context.fetch(nonChatKeepsakes).forEach(context.deleteTracked)
        }
        if !deletesChats {
            for message in records.messages where !Set(message.attachmentIDs).isDisjoint(with: deletedAttachmentIDs) {
                message.attachmentIDs.removeAll { deletedAttachmentIDs.contains($0) }
                if message.attachmentIDs.isEmpty, message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try KeepsakeReferenceRecord.removeChatReferences(messageIDs: [message.id], in: context)
                }
                message.updatedAt = .now
            }
        }
        if !deletesMoments {
            for moment in records.moments where !Set(moment.imageAttachmentIDs).isDisjoint(with: deletedAttachmentIDs) {
                moment.imageAttachmentIDs.removeAll { deletedAttachmentIDs.contains($0) }
                moment.updatedAt = .now
            }
        }
        try DocumentAttachmentRecord.forAttachments(attachments, in: context).forEach(context.deleteTracked)
        try DocumentExtractionRecord.forAttachments(attachments, in: context).forEach(context.deleteTracked)
        try DocumentIndexRecord.delete(for: attachments, in: context)
        attachments.forEach(context.deleteTracked)
    }

    private func deleteAllBusinessRecords(_ records: RecordSnapshot) throws {
        try ChatExcerptRecord.removeAll(in: context)
        try context.fetch(FetchDescriptor<KeepsakeReferenceRecord>()).forEach(context.deleteTracked)
        try context.fetch(FetchDescriptor<ChatEventRecord>()).forEach(context.deleteTracked)
        try context.fetch(FetchDescriptor<GroupMessageAudienceRecord>()).forEach(context.deleteTracked)
        try context.fetch(FetchDescriptor<MemoryMetadataRecord>()).forEach(context.deleteTracked)
        try context.fetch(FetchDescriptor<MemoryProvenanceRecord>()).forEach(context.deleteTracked)
        records.characters.forEach(context.deleteTracked)
        records.conversations.forEach(context.deleteTracked)
        records.messages.forEach(context.deleteTracked)
        records.attachments.forEach(context.deleteTracked)
        records.digests.forEach(context.deleteTracked)
        records.memories.forEach(context.deleteTracked)
        records.relationships.forEach(context.deleteTracked)
        records.groups.forEach(context.deleteTracked)
        try MomentMetadataRecord.delete(in: context)
        records.moments.forEach(context.deleteTracked)
        records.comments.forEach(context.deleteTracked)
        records.reactions.forEach(context.deleteTracked)
        records.profiles.forEach(context.deleteTracked)
        records.settings.forEach(context.deleteTracked)
    }

    private func targetedAttachments(
        records: RecordSnapshot,
        categories: Set<LocalDataCategory>,
        deletesAllBusinessData: Bool
    ) -> [AttachmentRecord] {
        guard !deletesAllBusinessData else { return records.attachments }
        return records.attachments.filter { attachment in
            (categories.contains(.chats) && attachment.messageID != nil)
                || (categories.contains(.moments) && attachment.momentID != nil)
                || (categories.contains(.images) && attachment.kindRawValue == AttachmentKind.image.rawValue)
                || (categories.contains(.audio) && attachment.kindRawValue == AttachmentKind.audio.rawValue)
                || (categories.contains(.files) && attachment.kindRawValue == AttachmentKind.file.rawValue)
        }
    }

    private func businessMediaPaths(records: RecordSnapshot) -> Set<String> {
        Set(records.characters.compactMap(\.avatarPath))
            .union(records.profiles.compactMap(\.avatarPath))
    }

    private func fingerprint(records: RecordSnapshot, includesRelationships: Bool) throws -> String {
        var identifiers: [String] = []
        if includesRelationships {
            let events = try context.fetch(FetchDescriptor<RelationshipEventRecord>())
            identifiers.append(contentsOf: events.map {
                fingerprintComponent("confirmedRelationshipEvent", $0.id.uuidString)
            })
        }
        identifiers.append(contentsOf: records.characters.map {
            fingerprintComponent("character", $0.id, $0.avatarPath ?? "", dateValue($0.updatedAt))
        })
        identifiers.append(contentsOf: records.conversations.map {
            fingerprintComponent("conversation", $0.id, dateValue($0.updatedAt))
        })
        identifiers.append(contentsOf: records.messages.map {
            fingerprintComponent(
                "message",
                $0.id,
                $0.attachmentIDs.sorted().joined(separator: ","),
                dateValue($0.updatedAt)
            )
        })
        identifiers.append(contentsOf: records.attachments.map {
            fingerprintComponent(
                "attachment",
                $0.id,
                $0.messageID ?? "",
                $0.momentID ?? "",
                $0.kindRawValue,
                $0.relativePath,
                $0.thumbnailRelativePath ?? ""
            )
        })
        appendFingerprint(records.digests, prefix: "digest", id: \.id, to: &identifiers)
        identifiers.append(contentsOf: records.memories.map {
            fingerprintComponent("memory", $0.id, dateValue($0.updatedAt))
        })
        identifiers.append(contentsOf: records.relationships.map {
            fingerprintComponent("relationship", $0.id, dateValue($0.updatedAt))
        })
        identifiers.append(contentsOf: records.groups.map {
            fingerprintComponent("group", $0.id, dateValue($0.updatedAt))
        })
        identifiers.append(contentsOf: records.moments.map {
            fingerprintComponent(
                "moment",
                $0.id,
                $0.imageAttachmentIDs.sorted().joined(separator: ","),
                dateValue($0.updatedAt)
            )
        })
        appendFingerprint(records.comments, prefix: "comment", id: \.id, to: &identifiers)
        appendFingerprint(records.reactions, prefix: "reaction", id: \.id, to: &identifiers)
        identifiers.append(contentsOf: records.configurations.map {
            fingerprintComponent("configuration", $0.capabilityRawValue, dateValue($0.updatedAt))
        })
        identifiers.append(contentsOf: records.profiles.map {
            fingerprintComponent("profile", $0.id, $0.avatarPath ?? "", dateValue($0.updatedAt))
        })
        identifiers.append(contentsOf: records.settings.map {
            fingerprintComponent("settings", $0.id, dateValue($0.updatedAt))
        })
        return identifiers.sorted().joined(separator: "|")
    }

    private func appendFingerprint<Record>(
        _ records: [Record],
        prefix: String,
        id: KeyPath<Record, String>,
        to identifiers: inout [String]
    ) {
        identifiers.append(contentsOf: records.map {
            fingerprintComponent(prefix, $0[keyPath: id])
        })
    }

    private func fingerprintComponent(_ values: String...) -> String {
        values.map { "\($0.utf8.count):\($0)" }.joined()
    }

    private func dateValue(_ date: Date) -> String {
        String(date.timeIntervalSinceReferenceDate.bitPattern)
    }

    private func recordSnapshot() throws -> RecordSnapshot {
        try RecordSnapshot(
            characters: context.fetch(FetchDescriptor<CharacterRecord>()),
            conversations: context.fetch(FetchDescriptor<ConversationRecord>()),
            messages: context.fetch(FetchDescriptor<MessageRecord>()),
            attachments: context.fetch(FetchDescriptor<AttachmentRecord>()),
            digests: context.fetch(FetchDescriptor<ConversationDigestRecord>()),
            memories: context.fetch(FetchDescriptor<MemoryRecord>()),
            relationships: context.fetch(FetchDescriptor<RelationshipRecord>()),
            groups: context.fetch(FetchDescriptor<RelationshipGroupRecord>()),
            moments: context.fetch(FetchDescriptor<MomentRecord>()),
            comments: context.fetch(FetchDescriptor<MomentCommentRecord>()),
            reactions: context.fetch(FetchDescriptor<MomentReactionRecord>()),
            configurations: context.fetch(FetchDescriptor<ModelConfigurationRecord>()),
            profiles: context.fetch(FetchDescriptor<UserProfileRecord>()),
            settings: context.fetch(FetchDescriptor<AppSettingsRecord>())
        )
    }

    private struct RecordSnapshot {
        let characters: [CharacterRecord]
        let conversations: [ConversationRecord]
        let messages: [MessageRecord]
        let attachments: [AttachmentRecord]
        let digests: [ConversationDigestRecord]
        let memories: [MemoryRecord]
        let relationships: [RelationshipRecord]
        let groups: [RelationshipGroupRecord]
        let moments: [MomentRecord]
        let comments: [MomentCommentRecord]
        let reactions: [MomentReactionRecord]
        let configurations: [ModelConfigurationRecord]
        let profiles: [UserProfileRecord]
        let settings: [AppSettingsRecord]
    }
}
