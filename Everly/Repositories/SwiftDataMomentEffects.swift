import Foundation
import SwiftData

@MainActor
enum SwiftDataMomentEffects {
    private static let memoryPrefix = "moment-interaction:"

    static func apply(
        to moment: MomentRecord, comments: [EverlyMomentComment], likes: [EverlyMomentReaction], in context: ModelContext
    ) throws {
        guard moment.visibilityRawValue != SocialVisibility.privateOnly.rawValue else { return }
        let userID = EverlyUserProfile.currentUserID
        var effects: [String: (titleKey: String, mood: CharacterEmotion.Valence, date: Date)] = [:]
        for comment in comments where comment.authorID != userID {
            effects[comment.authorID] = ("参与了动态评论", .neutral, comment.createdAt)
        }
        for like in likes where like.kind == .like && like.actorID != userID && effects[like.actorID] == nil {
            effects[like.actorID] = ("点赞了一条动态", .positive, like.createdAt)
        }
        if moment.authorID != userID {
            let commentDates = comments.filter { $0.authorID != moment.authorID }.map(\.createdAt)
            let likeDates = likes.filter { $0.kind == .like && $0.actorID != moment.authorID }.map(\.createdAt)
            if let date = (commentDates + likeDates).max() {
                let isLike = !likeDates.isEmpty
                effects[moment.authorID] = ("动态收到了互动", isLike ? .positive : .neutral, date)
            }
        }
        for (owner, effect) in effects {
            var query = FetchDescriptor<CharacterRecord>(predicate: #Predicate { $0.id == owner && !$0.isArchived })
            query.fetchLimit = 1
            guard try context.fetch(query).first != nil else { continue }
            let title = AppLocalization.string(effect.titleKey)
            let memory = EverlyMemory(
                id: prefix(for: moment.id) + Data(owner.utf8).base64EncodedString(), characterID: owner, conversationID: nil,
                kind: .event, title: title, detail: title, occurredAt: effect.date, createdAt: effect.date,
                updatedAt: effect.date, source: .momentInteraction, importance: 1, visibility: .internalOnly
            )
            let emotion = CharacterEmotion(
                characterID: owner, moodKey: "moment.interaction", valence: effect.mood, summary: "", updatedAt: effect.date
            )
            try SwiftDataActivityEffects.stage(memory, emotion: emotion, in: context)
        }
    }

    static func clear(momentIDs: Set<String>? = nil, in context: ModelContext) throws {
        if let momentIDs, momentIDs.isEmpty { return }
        let prefix = memoryPrefix
        let momentPrefixes = momentIDs.map { Set($0.map { Self.prefix(for: $0) }) }
        let query = FetchDescriptor<MemoryRecord>(predicate: #Predicate { $0.id.starts(with: prefix) })
        let records = try context.fetch(query).filter { record in
            guard let momentPrefixes, let separator = record.id.lastIndex(of: ":") else { return true }
            return momentPrefixes.contains(String(record.id[...separator]))
        }
        try SwiftDataMemoryMetadataCleanup.deleteMetadata(memoryIDs: Set(records.map(\.id)), in: context)
        records.forEach(context.deleteTracked)
    }

    private static func prefix(for momentID: String) -> String {
        "\(memoryPrefix)\(momentID.utf8.count):\(momentID):"
    }
}
