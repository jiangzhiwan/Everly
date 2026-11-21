import Foundation
import SwiftData

@MainActor
protocol ChatExcerptRepository: AnyObject {
    /// Returns current source text and the groups available for explicit user publication.
    func prepare(source: ConversationHistoryFocus) throws -> ChatExcerptDraft
    /// Revalidates the preview and persists the user message, provenance and group activity together.
    func publish(
        draft: ChatExcerptDraft, destination: ChatExcerptDraft.Destination, excerpt: String, userName: String
    ) throws -> (message: EverlyMessage, conversation: EverlyConversation)
}

@MainActor
final class SwiftDataChatExcerptRepository: ChatExcerptRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func prepare(source: ConversationHistoryFocus) throws -> ChatExcerptDraft {
        let original = try authorizedSource(source)
        let groupKind = EverlyConversationKind.group.rawValue
        let groups = try context.fetch(FetchDescriptor<ConversationRecord>(
            predicate: #Predicate { $0.kindRawValue == groupKind },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse), SortDescriptor(\.id)]
        ))
        let characters = try activeCharacterNames()
        return ChatExcerptDraft(
            id: UUID().uuidString, source: source, sourceVersion: original.updatedAt,
            author: original.senderName, text: original.text,
            destinations: groups.compactMap { destination(for: $0, activeCharacters: characters) }
        )
    }

    func publish(
        draft: ChatExcerptDraft, destination: ChatExcerptDraft.Destination, excerpt: String, userName: String
    ) throws -> (message: EverlyMessage, conversation: EverlyConversation) {
        let original = try authorizedSource(draft.source)
        guard original.updatedAt == draft.sourceVersion, original.text == draft.text,
              original.senderName == draft.author else {
            throw EverlyError.invalidInput(AppLocalization.string("原消息已变更，请重新选择摘录。"))
        }
        guard draft.destinations.contains(destination),
              let group = try conversation(id: destination.id),
              self.destination(for: group, activeCharacters: try activeCharacterNames()) == destination else {
            throw EverlyError.invalidInput(AppLocalization.string("群聊已变更，请重新选择。"))
        }
        guard let text = ChatExcerptDraft.validExcerpt(excerpt, in: original.text) else {
            throw EverlyError.invalidInput(AppLocalization.string("请选择原消息中的一段文字。"))
        }
        let messageID = draft.id
        let duplicate = FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.id == messageID })
        guard try context.fetchCount(duplicate) == 0 else { throw EverlyError.invalidInput(
            AppLocalization.string("这段摘录已发送。")
        ) }

        let now = Date.now
        let attribution = String(format: AppLocalization.string("转发自 %@"), original.senderName)
        let message = EverlyMessage(
            id: draft.id, conversationID: group.id, senderID: EverlyUserProfile.currentUserID,
            senderName: userName, role: .user, text: "\(attribution)\n\(text)", status: .sent,
            errorCode: nil, attachmentIDs: [], replacesMessageID: nil, createdAt: now, updatedAt: now
        )
        do {
            context.insert(MessageRecord(message: message))
            GroupMessageAudienceRecord.insert(for: message, in: group, context: context)
            context.insert(ChatExcerptRecord(draft: draft, createdAt: now))
            group.updatedAt = max(group.updatedAt, now)
            try context.save()
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
        return (message, group.domainModel)
    }

    private func authorizedSource(_ source: ConversationHistoryFocus) throws -> MessageRecord {
        let messageID = source.messageID
        let conversationID = source.conversationID
        let sent = MessageStatus.sent.rawValue
        let user = ChatRole.user.rawValue
        let assistant = ChatRole.assistant.rawValue
        guard let chat = try conversation(id: conversationID), chat.kindRawValue == EverlyConversationKind.direct.rawValue,
              chat.participantIDs.count == 1, let characterID = chat.participantIDs.first else {
            throw EverlyError.itemNotFound
        }
        var query = FetchDescriptor<MessageRecord>(predicate: #Predicate {
            $0.id == messageID && $0.conversationID == conversationID && $0.statusRawValue == sent
        })
        query.fetchLimit = 1
        guard let message = try context.fetch(query).first, message.attachmentIDs.isEmpty,
              !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (message.roleRawValue == user && message.senderID == EverlyUserProfile.currentUserID)
                || (message.roleRawValue == assistant && message.senderID == characterID) else {
            throw EverlyError.itemNotFound
        }
        return message
    }

    private func activeCharacterNames() throws -> [String: String] {
        let records = try context.fetch(FetchDescriptor<CharacterRecord>(predicate: #Predicate { !$0.isArchived }))
        return Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.name) })
    }

    private func destination(
        for group: ConversationRecord, activeCharacters: [String: String]
    ) -> ChatExcerptDraft.Destination? {
        let participants = Set(group.participantIDs)
        guard group.kindRawValue == EverlyConversationKind.group.rawValue,
              participants.count >= 2, participants.count == group.participantOrder.count,
              participants == Set(group.participantOrder) else { return nil }
        let members = group.participantOrder.compactMap { id in
            activeCharacters[id].map { ChatExcerptDraft.Member(id: id, name: $0) }
        }
        guard members.count == participants.count else { return nil }
        return .init(id: group.id, title: group.title, members: members)
    }

    private func conversation(id: String) throws -> ConversationRecord? {
        var query = FetchDescriptor<ConversationRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }
}
