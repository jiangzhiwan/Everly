import Foundation
import SwiftData

/// Stages participant-owned effects inside the same transaction as the shared event.
@MainActor
enum SwiftDataSocialEventEffects {
    static func apply(
        _ event: CharacterSocialEvent, first: CharacterRecord, second: CharacterRecord, in context: ModelContext
    ) throws {
        guard event.kind != .groupInvitation else { return }
        try stage(event, owner: first.id, peerName: second.name, in: context)
        try stage(event, owner: second.id, peerName: first.name, in: context)
    }

    static func removeMemories(for events: [CharacterSocialEventRecord], in context: ModelContext) throws {
        let ids = events.flatMap { event in
            event.participantIDs.map { CharacterSocialEvent.memoryID(eventID: event.id, characterID: $0) }
        }
        for offset in stride(from: 0, to: ids.count, by: 150) {
            let idsForBatch = Array(ids[offset..<min(offset + 150, ids.count)])
            let query = FetchDescriptor<MemoryRecord>(predicate: #Predicate { idsForBatch.contains($0.id) })
            try context.fetch(query).forEach(context.delete)
            try SwiftDataMemoryMetadataCleanup.deleteMetadata(memoryIDs: Set(idsForBatch), in: context)
        }
    }

    private static func stage(
        _ event: CharacterSocialEvent, owner: String, peerName: String, in context: ModelContext
    ) throws {
        let memoryID = CharacterSocialEvent.memoryID(eventID: event.id, characterID: owner)
        let memory = EverlyMemory(
            id: memoryID, characterID: owner, conversationID: nil, kind: .event, title: event.title,
            detail: [peerName, event.title, event.summary].filter { !$0.isEmpty }.joined(separator: " · "),
            occurredAt: event.occurredAt, createdAt: event.createdAt, updatedAt: event.updatedAt,
            source: .socialEvent, importance: 1, visibility: .internalOnly
        )
        let emotion = CharacterEmotion(
            characterID: owner, moodKey: "social.\(event.kind.rawValue)", valence: valence(for: event.kind),
            summary: "", updatedAt: event.occurredAt
        )
        try SwiftDataActivityEffects.stage(memory, emotion: emotion, in: context)
    }

    private static func valence(for kind: CharacterSocialEvent.Kind) -> CharacterEmotion.Valence {
        switch kind {
        case .interaction, .gathering, .groupInvitation: .neutral
        case .cooperation, .reconciliation: .positive
        case .dispute: .negative
        }
    }
}
