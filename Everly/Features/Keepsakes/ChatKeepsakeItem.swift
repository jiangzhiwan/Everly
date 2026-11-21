struct ChatKeepsakeItem: Identifiable {
    let source: ConversationHistoryFocus
    let conversationTitle: String
    let message: ChatMessage

    var id: String { source.messageID }
}
