import Foundation
import SwiftData

/// Runs the real storage queries with a local temporary database on macOS.
@main
struct ConversationHistoryCheck {
    struct FailedCheck: Error {
        let description: String
    }

    @MainActor
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                FileHandle.standardError.write(Data("Unable to remove temporary test store.\n".utf8))
            }
        }
        let oldStore = directory.appendingPathComponent("Everly.store")
        let sentinel = Data("Old storage stays untouched.".utf8)
        try sentinel.write(to: oldStore)
        let storage = EverlyStorageLocation(applicationSupportURL: directory)
        let cutoff = Date(timeIntervalSince1970: 1_000)
        try seed(storage, cutoff: cutoff)
        let container = try EverlyModelContainerFactory.make(storage: storage)
        let query = SwiftDataConversationHistory(context: ModelContext(container))
        try checkHistory(query)
        try checkUnread(query, cutoff: cutoff)
        try require(try Data(contentsOf: oldStore) == sentinel, "Old store changed")
        print("Conversation history: 263 rows, timestamp ties, persisted reopen, exact unread counts, visit bounds and legacy storage isolation passed.")
    }

    @MainActor
    private static func seed(_ storage: EverlyStorageLocation, cutoff: Date) throws {
        let container = try EverlyModelContainerFactory.make(storage: storage)
        let context = ModelContext(container)
        for index in 0..<263 {
            let timestamp = cutoff.addingTimeInterval(Double(index / 53))
            let id = String(format: "%03d", index)
            context.insert(record(id, in: "chat", time: timestamp,
                                  role: index.isMultiple(of: 3) ? .user : .assistant,
                                  status: index.isMultiple(of: 5) ? .failed : .sent))
        }
        context.insert(record("other", in: "other-chat", time: cutoff.addingTimeInterval(100)))
        try context.save()
    }

    @MainActor
    private static func checkHistory(_ query: SwiftDataConversationHistory) throws {
        var cursor: ConversationHistoryCursor?
        var descending: [String] = []
        repeat {
            let page = try query.page(conversationID: "chat", before: cursor, limit: 19)
            try require(!page.messages.isEmpty && page.messages.count <= 19, "Page size")
            descending += page.messages.reversed().map(\.id)
            cursor = page.olderCursor
            try require(descending.count <= 263, "Non-advancing cursor")
        } while cursor != nil
        let expected = (0..<263).reversed().map { String(format: "%03d", $0) }
        try require(descending == expected, "Missing, duplicated, or misordered messages")
        let empty = try query.page(conversationID: "unknown", before: nil, limit: 10)
        try require(empty.messages.isEmpty && empty.olderCursor == nil, "Empty history")
        let capped = try query.page(conversationID: "chat", before: nil, limit: Int.max)
        try require(capped.messages.count == ConversationHistoryPage.maximumSize, "Oversize request")
        let clamped = try query.page(conversationID: "chat", before: nil, limit: Int.min)
        try require(clamped.messages.count == 1, "Nonpositive size")
        if let removedBoundary = clamped.olderCursor {
            let page = try query.page(conversationID: "chat", before: removedBoundary, limit: 1)
            try require(page.messages.first?.id == "261", "Cursor boundary must be exclusive")
        } else {
            throw FailedCheck(description: "Missing older cursor")
        }
    }

    @MainActor
    private static func checkUnread(_ query: SwiftDataConversationHistory, cutoff: Date) throws {
        let overview = try query.overview(conversationID: "chat", lastReadAt: cutoff)
        let unread = (53..<263).filter { !$0.isMultiple(of: 3) && !$0.isMultiple(of: 5) }.count
        try require(overview.latest?.id == "262" && overview.unreadCount == unread, "Preview/unread count")
        let other = try query.overview(conversationID: "other-chat", lastReadAt: nil)
        try require(other.latest?.id == "other" && other.unreadCount == 1, "Conversation isolation")
    }

    private static func record(
        _ id: String, in conversation: String, time: Date,
        role: ChatRole = .assistant, status: MessageStatus = .sent
    ) -> MessageRecord {
        MessageRecord(message: EverlyMessage(
            id: id, conversationID: conversation, senderID: "sender", senderName: "Sender", role: role,
            text: "Message \(id)", status: status, errorCode: nil, attachmentIDs: [],
            replacesMessageID: nil, createdAt: time, updatedAt: time
        ))
    }

    private static func require(_ condition: Bool, _ description: String) throws {
        if !condition { throw FailedCheck(description: description) }
    }
}
