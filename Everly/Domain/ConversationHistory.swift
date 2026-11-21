import Foundation

/// A stable cursor even when several messages share the same timestamp.
struct ConversationHistoryCursor: Equatable, Sendable {
    let createdAt: Date
    let id: String

    init(message: EverlyMessage) {
        createdAt = message.createdAt
        id = message.id
    }
}

struct ConversationHistoryPage: Equatable, Sendable {
    static let defaultSize = 50
    static let maximumSize = 200

    /// Oldest first, ready for rendering.
    let messages: [EverlyMessage]
    let olderCursor: ConversationHistoryCursor?
}

struct ConversationMessageOverview {
    let latest: EverlyMessage?
    let unreadCount: Int
}

struct ConversationHistoryFocus: Hashable, Sendable {
    let conversationID: String
    let messageID: String
}
