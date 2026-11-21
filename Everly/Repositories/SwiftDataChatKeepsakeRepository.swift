import Foundation
import SwiftData

struct ChatKeepsake: Identifiable {
    let source: ConversationHistoryFocus
    let conversationTitle: String
    let message: EverlyMessage

    var id: String { source.messageID }
}

@MainActor
protocol ChatKeepsakeRepository: AnyObject {
    func save(_ source: ConversationHistoryFocus) throws
    func remove(_ source: ConversationHistoryFocus) throws
    func list() throws -> [ChatKeepsake]
}

/// Saves a live reference to a visible message. Its attachments continue to belong to the message.
@MainActor
final class SwiftDataChatKeepsakeRepository: ChatKeepsakeRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func save(_ source: ConversationHistoryFocus) throws {
        guard let message = try message(id: source.messageID),
              message.conversationID == source.conversationID,
              let conversation = try conversation(id: source.conversationID),
              try isVisible(message) else { throw EverlyError.itemNotFound }
        let id = KeepsakeReferenceRecord.chatID(sourceID: message.id)
        if try KeepsakeReferenceRecord.find(id: id, in: context) != nil { return }
        let characterID = conversation.kindRawValue == EverlyConversationKind.direct.rawValue
            ? conversation.participantIDs.first : nil
        let now = Date.now
        context.insert(KeepsakeReferenceRecord(keepsake: KeepsakeReference(
            id: id, characterID: characterID, kind: .message, sourceID: message.id,
            mediaAttachmentID: nil, note: "", createdAt: now, updatedAt: now
        )))
        try persist()
    }

    func remove(_ source: ConversationHistoryFocus) throws {
        guard let message = try message(id: source.messageID),
              message.conversationID == source.conversationID,
              let record = try KeepsakeReferenceRecord.find(
                  id: KeepsakeReferenceRecord.chatID(sourceID: source.messageID), in: context
              ), record.sourceID == source.messageID else { return }
        context.deleteTracked(record)
        try persist()
    }

    func list() throws -> [ChatKeepsake] {
        let prefix = KeepsakeReferenceRecord.chatPrefix
        let query = FetchDescriptor<KeepsakeReferenceRecord>(
            predicate: #Predicate { $0.id.starts(with: prefix) },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse), SortDescriptor(\.id)]
        )
        return try context.fetch(query).compactMap { row in
            guard let message = try message(id: row.sourceID),
                  row.id == KeepsakeReferenceRecord.chatID(sourceID: message.id),
                  row.kindRawValue == KeepsakeReference.Kind.message.rawValue, row.dataVersion == 1,
                  let conversation = try conversation(id: message.conversationID), try isVisible(message) else {
                return nil
            }
            return ChatKeepsake(
                source: .init(conversationID: message.conversationID, messageID: message.id),
                conversationTitle: conversation.title,
                message: message.domainModel
            )
        }
    }

    private func isVisible(_ message: MessageRecord) throws -> Bool {
        guard message.statusRawValue == MessageStatus.sent.rawValue,
              let role = ChatRole(rawValue: message.roleRawValue),
              role == .assistant || (role == .user && message.senderID == EverlyUserProfile.currentUserID) else {
            return false
        }
        if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        let id = message.id
        let image = AttachmentKind.image.rawValue
        let query = FetchDescriptor<AttachmentRecord>(predicate: #Predicate {
            $0.messageID == id && $0.momentID == nil && $0.kindRawValue == image
        })
        let attachedIDs = Set(message.attachmentIDs)
        return try context.fetch(query).contains { attachedIDs.contains($0.id) }
    }

    private func message(id: String) throws -> MessageRecord? {
        var query = FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }

    private func conversation(id: String) throws -> ConversationRecord? {
        var query = FetchDescriptor<ConversationRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }

    private func persist() throws {
        do {
            try context.save()
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
    }
}
