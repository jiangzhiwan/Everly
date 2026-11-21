import Foundation
import SwiftData

/// Provenance for a user-published excerpt. The destination message owns its visible text.
@Model
final class ChatExcerptRecord {
    @Attribute(.unique) var id: String
    var sourceConversationID: String
    var sourceMessageID: String
    var sourceVersion: Date
    var createdAt: Date

    init(draft: ChatExcerptDraft, createdAt: Date) {
        id = draft.id
        sourceConversationID = draft.source.conversationID
        sourceMessageID = draft.source.messageID
        sourceVersion = draft.sourceVersion
        self.createdAt = createdAt
    }

    @MainActor
    static func removeLinks(messageIDs: Set<String>, in context: ModelContext) throws {
        let batchSize = 200
        let keys = Array(messageIDs)
        for offset in stride(from: 0, to: keys.count, by: batchSize) {
            let batch = Array(keys[offset..<min(offset + batchSize, keys.count)])
            let descriptor = FetchDescriptor<ChatExcerptRecord>(predicate: #Predicate {
                batch.contains($0.id) || batch.contains($0.sourceMessageID)
            })
            try context.fetch(descriptor).forEach(context.deleteTracked)
        }
    }

    @MainActor
    static func removeAll(in context: ModelContext) throws {
        try context.fetch(FetchDescriptor<ChatExcerptRecord>()).forEach(context.deleteTracked)
    }
}

extension ChatExcerptRecord {
    convenience init(backup: BackupBusinessSnapshot.Excerpt) {
        let draft = ChatExcerptDraft(
            id: backup.messageID, source: .init(conversationID: backup.sourceConversationID, messageID: backup.sourceMessageID),
            sourceVersion: backup.sourceVersion, author: "", text: "", destinations: []
        )
        self.init(draft: draft, createdAt: backup.createdAt)
    }
}
