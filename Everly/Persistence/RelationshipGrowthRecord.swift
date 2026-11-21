import Foundation
import SwiftData

/// One observation per source message, with no transcript or model-generated text.
@Model
final class RelationshipGrowthRecord {
    @Attribute(.unique) var messageID: String
    var conversationID: String
    var characterID: String
    var signalRawValue: String
    var occurredAt: Date

    init(message: MessageRecord, characterID: String, signal: RelationshipGrowthSignal) {
        messageID = message.id
        conversationID = message.conversationID
        self.characterID = characterID
        signalRawValue = signal.rawValue
        occurredAt = message.createdAt
    }

    @MainActor
    static func invalidate(messageIDs: Set<String>, in context: ModelContext) throws {
        guard !messageIDs.isEmpty else { return }
        let ids = Array(messageIDs)
        let batchSize = 200
        for offset in stride(from: 0, to: ids.count, by: batchSize) {
            let batch = Array(ids[offset..<min(offset + batchSize, ids.count)])
            try context.fetch(FetchDescriptor<RelationshipGrowthRecord>(
                predicate: #Predicate { batch.contains($0.messageID) }
            )).forEach(context.deleteTracked)
        }
    }

    @MainActor
    static func clear(conversationID: String, in context: ModelContext) throws {
        try context.fetch(FetchDescriptor<RelationshipGrowthRecord>(
            predicate: #Predicate { $0.conversationID == conversationID }
        )).forEach(context.deleteTracked)
    }

    @MainActor
    static func clear(characterID: String? = nil, in context: ModelContext) throws {
        let clearsAll = characterID == nil
        let id = characterID ?? ""
        try context.fetch(FetchDescriptor<RelationshipGrowthRecord>(
            predicate: #Predicate { clearsAll || $0.characterID == id }
        )).forEach(context.deleteTracked)
    }

    @MainActor
    static func latest(
        characterID: String, signals: [RelationshipGrowthSignal], limit: Int, in context: ModelContext
    ) throws -> [RelationshipGrowthRecord] {
        let signalValues = signals.map(\.rawValue)
        var query = FetchDescriptor<RelationshipGrowthRecord>(
            predicate: #Predicate { $0.characterID == characterID && signalValues.contains($0.signalRawValue) },
            sortBy: [SortDescriptor(\.occurredAt, order: .reverse), SortDescriptor(\.messageID)]
        )
        query.fetchLimit = limit
        return try context.fetch(query)
    }
}
