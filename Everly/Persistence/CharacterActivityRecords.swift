import Foundation
import SwiftData

/// V8 records for character activity: emotions, life events, social bonds and
/// events, keepsakes and bounded resource usage tallies. All are additive;
/// older stores migrate with no backfill.

@Model
final class CharacterEmotionRecord {
    @Attribute(.unique) var characterID: String
    var moodKey: String
    var valenceRawValue: String
    var summary: String
    var createdAt: Date
    var updatedAt: Date
    var dataVersion: Int = 1

    init(emotion: CharacterEmotion, createdAt: Date) {
        characterID = emotion.characterID
        moodKey = emotion.moodKey
        valenceRawValue = emotion.valence.rawValue
        summary = emotion.summary
        self.createdAt = createdAt
        updatedAt = emotion.updatedAt
    }

    func update(_ emotion: CharacterEmotion) {
        moodKey = emotion.moodKey
        valenceRawValue = emotion.valence.rawValue
        summary = emotion.summary
        updatedAt = emotion.updatedAt
    }

    func value() throws -> CharacterEmotion {
        guard dataVersion == 1, let valence = CharacterEmotion.Valence(rawValue: valenceRawValue) else {
            throw EverlyError.persistenceFailed
        }
        return CharacterEmotion(
            characterID: characterID, moodKey: moodKey, valence: valence, summary: summary, updatedAt: updatedAt
        )
    }

    @MainActor
    static func find(characterID: String, in context: ModelContext) throws -> CharacterEmotionRecord? {
        var query = FetchDescriptor<CharacterEmotionRecord>(predicate: #Predicate { $0.characterID == characterID })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }
}

@Model
final class CharacterLifeEventRecord {
    @Attribute(.unique) var id: String
    var characterID: String
    var kindRawValue: String
    var title: String
    var summary: String
    var sourceMomentID: String?
    var occurredAt: Date
    var createdAt: Date
    var updatedAt: Date
    var dataVersion: Int = 1

    init(event: CharacterLifeEvent) {
        id = event.id
        characterID = event.characterID
        kindRawValue = event.kind.rawValue
        title = event.title
        summary = event.summary
        sourceMomentID = event.sourceMomentID
        occurredAt = event.occurredAt
        createdAt = event.createdAt
        updatedAt = event.updatedAt
    }

    func update(_ event: CharacterLifeEvent) {
        kindRawValue = event.kind.rawValue
        title = event.title
        summary = event.summary
        sourceMomentID = event.sourceMomentID
        occurredAt = event.occurredAt
        updatedAt = event.updatedAt
    }

    func value() throws -> CharacterLifeEvent {
        guard dataVersion == 1, let kind = CharacterLifeEvent.Kind(rawValue: kindRawValue) else {
            throw EverlyError.persistenceFailed
        }
        return CharacterLifeEvent(
            id: id, characterID: characterID, kind: kind, title: title, summary: summary,
            sourceMomentID: sourceMomentID, occurredAt: occurredAt, createdAt: createdAt, updatedAt: updatedAt
        )
    }

    @MainActor
    static func forCharacter(
        _ characterID: String, limit: Int? = nil, in context: ModelContext
    ) throws -> [CharacterLifeEventRecord] {
        var query = FetchDescriptor<CharacterLifeEventRecord>(
            predicate: #Predicate { $0.characterID == characterID },
            sortBy: [SortDescriptor(\.occurredAt, order: .reverse), SortDescriptor(\.id)]
        )
        query.fetchLimit = limit
        return try context.fetch(query)
    }
}

@Model
final class CharacterSocialBondRecord {
    @Attribute(.unique) var id: String
    var firstCharacterID: String
    var secondCharacterID: String
    var kindRawValue: String
    var createdAt: Date
    var updatedAt: Date
    var dataVersion: Int = 1

    init(bond: CharacterSocialBond) {
        id = bond.id
        firstCharacterID = bond.firstCharacterID
        secondCharacterID = bond.secondCharacterID
        kindRawValue = bond.kind.rawValue
        createdAt = bond.createdAt
        updatedAt = bond.updatedAt
    }

    func update(_ bond: CharacterSocialBond) {
        kindRawValue = bond.kind.rawValue
        updatedAt = bond.updatedAt
    }

    func value() throws -> CharacterSocialBond {
        guard dataVersion == 1, let kind = CharacterSocialBond.Kind(rawValue: kindRawValue) else {
            throw EverlyError.persistenceFailed
        }
        return CharacterSocialBond(
            id: id, firstCharacterID: firstCharacterID, secondCharacterID: secondCharacterID,
            kind: kind, createdAt: createdAt, updatedAt: updatedAt
        )
    }

    @MainActor
    static func forCharacter(_ characterID: String, in context: ModelContext) throws -> [CharacterSocialBondRecord] {
        try context.fetch(FetchDescriptor<CharacterSocialBondRecord>(
            predicate: #Predicate { $0.firstCharacterID == characterID || $0.secondCharacterID == characterID }
        ))
    }
}

@Model
final class CharacterSocialEventRecord {
    @Attribute(.unique) var id: String
    var bondID: String
    var participantIDs: [String]
    var kindRawValue: String
    var title: String
    var summary: String
    var occurredAt: Date
    var createdAt: Date
    var updatedAt: Date
    var dataVersion: Int = 1

    init(event: CharacterSocialEvent) {
        id = event.id
        bondID = event.bondID
        participantIDs = event.participantIDs
        kindRawValue = event.kind.rawValue
        title = event.title
        summary = event.summary
        occurredAt = event.occurredAt
        createdAt = event.createdAt
        updatedAt = event.updatedAt
    }

    func value() throws -> CharacterSocialEvent {
        guard dataVersion == 1, let kind = CharacterSocialEvent.Kind(rawValue: kindRawValue) else {
            throw EverlyError.persistenceFailed
        }
        return CharacterSocialEvent(
            id: id, bondID: bondID, participantIDs: participantIDs, kind: kind,
            title: title, summary: summary, occurredAt: occurredAt, createdAt: createdAt, updatedAt: updatedAt
        )
    }

    @MainActor
    static func forBond(
        _ bondID: String, limit: Int? = nil, in context: ModelContext
    ) throws -> [CharacterSocialEventRecord] {
        var query = FetchDescriptor<CharacterSocialEventRecord>(
            predicate: #Predicate { $0.bondID == bondID },
            sortBy: [SortDescriptor(\.occurredAt, order: .reverse), SortDescriptor(\.id)]
        )
        query.fetchLimit = limit
        return try context.fetch(query)
    }
}

@Model
final class KeepsakeReferenceRecord {
    static let chatPrefix = "chat-keep:"

    static func chatID(sourceID: String) -> String { chatPrefix + sourceID }

    @MainActor
    static func removeChatReferences(messageIDs: Set<String>, in context: ModelContext) throws {
        let ids = messageIDs.map(chatID(sourceID:))
        let batchSize = 200
        for offset in stride(from: 0, to: ids.count, by: batchSize) {
            let batch = Array(ids[offset..<min(offset + batchSize, ids.count)])
            let query = FetchDescriptor<KeepsakeReferenceRecord>(predicate: #Predicate { batch.contains($0.id) })
            try context.fetch(query).forEach(context.delete)
        }
    }

    @MainActor
    static func removeAllChatReferences(in context: ModelContext) throws {
        let prefix = chatPrefix
        let query = FetchDescriptor<KeepsakeReferenceRecord>(predicate: #Predicate { $0.id.starts(with: prefix) })
        try context.fetch(query).forEach(context.delete)
    }

    @Attribute(.unique) var id: String
    var characterID: String?
    var kindRawValue: String
    var sourceID: String
    var mediaAttachmentID: String?
    var note: String
    var createdAt: Date
    var updatedAt: Date
    var dataVersion: Int = 1

    init(keepsake: KeepsakeReference) {
        id = keepsake.id
        characterID = keepsake.characterID
        kindRawValue = keepsake.kind.rawValue
        sourceID = keepsake.sourceID
        mediaAttachmentID = keepsake.mediaAttachmentID
        note = keepsake.note
        createdAt = keepsake.createdAt
        updatedAt = keepsake.updatedAt
    }

    func update(_ keepsake: KeepsakeReference) {
        kindRawValue = keepsake.kind.rawValue
        sourceID = keepsake.sourceID
        mediaAttachmentID = keepsake.mediaAttachmentID
        note = keepsake.note
        updatedAt = keepsake.updatedAt
    }

    func value() throws -> KeepsakeReference {
        guard dataVersion == 1, let kind = KeepsakeReference.Kind(rawValue: kindRawValue) else {
            throw EverlyError.persistenceFailed
        }
        return KeepsakeReference(
            id: id, characterID: characterID, kind: kind, sourceID: sourceID,
            mediaAttachmentID: mediaAttachmentID, note: note, createdAt: createdAt, updatedAt: updatedAt
        )
    }
}

@Model
final class ResourceUsageTallyRecord {
    @Attribute(.unique) var id: String
    var characterID: String?
    var kindRawValue: String
    var requestCount: Int
    var inputTokenCount: Int64
    var outputTokenCount: Int64
    var mediaCount: Int
    var dayKey: String
    var createdAt: Date
    var updatedAt: Date
    var dataVersion: Int = 1

    init(usage: ResourceUsageRecord) {
        id = usage.id
        characterID = usage.characterID
        kindRawValue = usage.kind.rawValue
        requestCount = usage.requestCount
        inputTokenCount = usage.inputTokenCount
        outputTokenCount = usage.outputTokenCount
        mediaCount = usage.mediaCount
        dayKey = usage.dayKey
        createdAt = usage.createdAt
        updatedAt = usage.updatedAt
    }

    func value() throws -> ResourceUsageRecord {
        guard dataVersion == 1, let kind = ResourceUsageRecord.Kind(rawValue: kindRawValue) else {
            throw EverlyError.persistenceFailed
        }
        return ResourceUsageRecord(
            id: id, characterID: characterID, kind: kind, requestCount: requestCount,
            inputTokenCount: inputTokenCount, outputTokenCount: outputTokenCount,
            mediaCount: mediaCount, dayKey: dayKey, createdAt: createdAt, updatedAt: updatedAt
        )
    }
}
