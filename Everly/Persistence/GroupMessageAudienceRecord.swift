import Foundation
import SwiftData

/// Records the recipients at publication. A missing row has no verified audience.
@Model
final class GroupMessageAudienceRecord {
    @Attribute(.unique) var id: String
    var conversationID: String
    var participantIDs: [String]
    var createdAt: Date

    init(message: EverlyMessage, participantIDs: [String]) {
        id = message.id
        conversationID = message.conversationID
        self.participantIDs = Array(Set(participantIDs)).sorted()
        createdAt = message.createdAt
    }

    @MainActor
    static func insert(for message: EverlyMessage, in conversation: ConversationRecord?, context: ModelContext) {
        guard let conversation, conversation.kindRawValue == EverlyConversationKind.group.rawValue else { return }
        context.insert(Self(message: message, participantIDs: conversation.participantIDs))
    }

    @MainActor
    static func find(messageIDs: Set<String>, in context: ModelContext) throws -> [GroupMessageAudienceRecord] {
        let batchSize = 200
        let keys = Array(messageIDs)
        var rows: [GroupMessageAudienceRecord] = []
        for offset in stride(from: 0, to: keys.count, by: batchSize) {
            let batch = Array(keys[offset..<min(offset + batchSize, keys.count)])
            let query = FetchDescriptor<GroupMessageAudienceRecord>(predicate: #Predicate { batch.contains($0.id) })
            rows.append(contentsOf: try context.fetch(query))
        }
        return rows
    }

    @MainActor
    static func remove(messageIDs: Set<String>, in context: ModelContext) throws {
        try find(messageIDs: messageIDs, in: context).forEach(context.deleteTracked)
    }
}
