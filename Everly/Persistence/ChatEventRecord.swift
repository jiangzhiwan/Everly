import Foundation
import SwiftData

@Model
final class ChatEventRecord {
    @Attribute(.unique) var id: String
    var conversationID: String
    var kindRawValue: String
    var day: Date
    var dataVersion: Int
    var createdAt: Date
    var updatedAt: Date

    init(event: ChatEvent, message: EverlyMessage) {
        id = message.id
        conversationID = message.conversationID
        kindRawValue = event.kind.rawValue
        day = event.day
        dataVersion = ChatEvent.dataVersion
        createdAt = message.createdAt
        updatedAt = message.updatedAt
    }

    var event: ChatEvent? {
        guard dataVersion == ChatEvent.dataVersion,
              let kind = ChatEvent.Kind(rawValue: kindRawValue) else { return nil }
        return ChatEvent(kind: kind, storedDay: day)
    }

    @MainActor
    static func find(messageIDs: Set<String>, in context: ModelContext) throws -> [ChatEventRecord] {
        let batchSize = 200
        let keys = Array(messageIDs)
        return try stride(from: 0, to: keys.count, by: batchSize).flatMap { offset in
            let batch = Array(keys[offset..<min(offset + batchSize, keys.count)])
            return try context.fetch(FetchDescriptor<ChatEventRecord>(
                predicate: #Predicate { batch.contains($0.id) }
            ))
        }
    }

    @MainActor
    static func remove(messageIDs: Set<String>, in context: ModelContext) throws {
        try find(messageIDs: messageIDs, in: context).forEach(context.deleteTracked)
    }
}
