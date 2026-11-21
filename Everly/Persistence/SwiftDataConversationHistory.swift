import Foundation
import SwiftData

/// Bounded message reads shared by startup previews and conversation history.
@MainActor
struct SwiftDataConversationHistory {
    let context: ModelContext
    static let focusSideLimit = 24

    func page(
        conversationID: String,
        before cursor: ConversationHistoryCursor?,
        limit: Int
    ) throws -> ConversationHistoryPage {
        let size = min(max(1, limit), ConversationHistoryPage.maximumSize)
        let descending = try recent(conversationID: conversationID, before: cursor, limit: size + 1)
        let messages = Array(descending.prefix(size).reversed()).map(\.domainModel)
        let olderCursor = descending.count > size ? messages.first.map(ConversationHistoryCursor.init) : nil
        return ConversationHistoryPage(messages: messages, olderCursor: olderCursor)
    }

    func overview(conversationID: String, lastReadAt: Date?) throws -> ConversationMessageOverview {
        let latest = try recent(conversationID: conversationID, before: nil, limit: 1).first
        let readBoundary = lastReadAt ?? .distantPast
        let assistant = ChatRole.assistant.rawValue
        let sent = MessageStatus.sent.rawValue
        let unread = try context.fetchCount(FetchDescriptor<MessageRecord>(predicate: #Predicate {
            $0.conversationID == conversationID && $0.roleRawValue == assistant
                && $0.statusRawValue == sent && $0.createdAt > readBoundary
        }))
        return ConversationMessageOverview(latest: latest?.domainModel, unreadCount: unread)
    }

    func around(_ focus: ConversationHistoryFocus) throws -> [EverlyMessage]? {
        let conversationID = focus.conversationID
        let messageID = focus.messageID
        var target = FetchDescriptor<MessageRecord>(predicate: #Predicate {
            $0.conversationID == conversationID && $0.id == messageID
        })
        target.fetchLimit = 1
        let sent = MessageStatus.sent.rawValue
        let user = ChatRole.user.rawValue
        let assistant = ChatRole.assistant.rawValue
        guard let message = try context.fetch(target).first,
              message.statusRawValue == sent,
              message.roleRawValue == user || message.roleRawValue == assistant else { return nil }
        let date = message.createdAt
        var older = FetchDescriptor<MessageRecord>(predicate: #Predicate {
            $0.conversationID == conversationID && $0.statusRawValue == sent
                && ($0.roleRawValue == user || $0.roleRawValue == assistant)
                && ($0.createdAt < date || ($0.createdAt == date && $0.id < messageID))
        }, sortBy: Self.sort(order: .reverse))
        var newer = FetchDescriptor<MessageRecord>(predicate: #Predicate {
            $0.conversationID == conversationID && $0.statusRawValue == sent
                && ($0.roleRawValue == user || $0.roleRawValue == assistant)
                && ($0.createdAt > date || ($0.createdAt == date && $0.id > messageID))
        }, sortBy: Self.sort(order: .forward))
        older.fetchLimit = Self.focusSideLimit
        newer.fetchLimit = Self.focusSideLimit
        let before = try context.fetch(older).reversed().map(\.domainModel)
        let after = try context.fetch(newer).map(\.domainModel)
        return before + [message.domainModel] + after
    }

    private func recent(
        conversationID: String,
        before cursor: ConversationHistoryCursor?,
        limit: Int
    ) throws -> [MessageRecord] {
        let predicate: Predicate<MessageRecord>
        if let cursor {
            let boundary = cursor.createdAt
            let boundaryID = cursor.id
            predicate = #Predicate {
                $0.conversationID == conversationID && ($0.createdAt < boundary
                    || ($0.createdAt == boundary && $0.id < boundaryID))
            }
        } else {
            predicate = #Predicate { $0.conversationID == conversationID }
        }
        var descriptor = FetchDescriptor(predicate: predicate, sortBy: Self.sort(order: .reverse))
        descriptor.fetchLimit = limit
        return try context.fetch(descriptor)
    }

    private static func sort(order: SortOrder) -> [SortDescriptor<MessageRecord>] {
        [SortDescriptor(\.createdAt, order: order), SortDescriptor(\.id, order: order)]
    }
}
