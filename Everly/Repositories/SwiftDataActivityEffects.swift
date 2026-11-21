import Foundation
import SwiftData

/// Stages private memory and emotion changes inside the caller's transaction.
@MainActor
enum SwiftDataActivityEffects {
    static func stage(_ memory: EverlyMemory, emotion: CharacterEmotion, in context: ModelContext) throws {
        let id = memory.id
        var query = FetchDescriptor<MemoryRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        if let existing = try context.fetch(query).first {
            if existing.updatedAt <= memory.updatedAt {
                existing.title = memory.title
                existing.detail = memory.detail
                existing.updatedAt = memory.updatedAt
                var metadata = FetchDescriptor<MemoryMetadataRecord>(predicate: #Predicate { $0.memoryID == id })
                metadata.fetchLimit = 1
                try context.fetch(metadata).first?.updatedAt = memory.updatedAt
            }
        } else {
            let owner = memory.characterID
            var memories = FetchDescriptor<MemoryRecord>(
                predicate: #Predicate { $0.characterID == owner },
                sortBy: [SortDescriptor(\.updatedAt), SortDescriptor(\.id)]
            )
            let excess = try context.fetchCount(memories) - EverlyMemory.maximumPerCharacter + 1
            if excess > 0 {
                memories.fetchLimit = excess
                let evicted = try context.fetch(memories)
                try SwiftDataMemoryMetadataCleanup.deleteMetadata(memoryIDs: Set(evicted.map(\.id)), in: context)
                evicted.forEach(context.delete)
            }
            context.insert(MemoryRecord(memory: memory))
            context.insert(MemoryMetadataRecord(
                memoryID: id, characterID: owner, source: memory.source,
                importance: memory.importance, visibility: memory.visibility, updatedAt: memory.updatedAt
            ))
        }
        if let existing = try CharacterEmotionRecord.find(characterID: emotion.characterID, in: context) {
            if existing.updatedAt <= emotion.updatedAt { existing.update(emotion) }
        } else {
            context.insert(CharacterEmotionRecord(emotion: emotion, createdAt: memory.createdAt))
        }
    }
}
