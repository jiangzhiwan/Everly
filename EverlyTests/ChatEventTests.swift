import SwiftData
import XCTest
@testable import Everly

@MainActor
final class ChatEventTests: XCTestCase {
    func testV15MigrationKeepsMessagesAndReopensEventWithLinkedMedia() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) } // Temporary test store.
        let storage = EverlyStorageLocation(applicationSupportURL: root)
        try FileManager.default.createDirectory(at: storage.directory, withIntermediateDirectories: true)
        let conversation = makeConversation()
        let original = makeMessage(id: "original", in: conversation)
        do {
            let schema = Schema(versionedSchema: EverlySchemaV15.self)
            let config = ModelConfiguration("Everly", schema: schema, url: storage.database, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [config])
            container.mainContext.insert(ConversationRecord(conversation: conversation))
            container.mainContext.insert(MessageRecord(message: original))
            try container.mainContext.save()
        }

        let event = ChatEvent(kind: .anniversary, selectedDate: .now)
        var message = makeMessage(id: "event", in: conversation)
        let photo = makePhoto(messageID: message.id)
        message.attachmentIDs = [photo.id]
        do {
            let container = try EverlyModelContainerFactory.make(storage: storage)
            let repository = SwiftDataConversationRepository(context: container.mainContext)
            let history = try repository.fetchMessages(conversationID: conversation.id)
            XCTAssertEqual(history, [original])
            XCTAssertTrue(try repository.chatEvents(for: history).isEmpty)
            let media = SwiftDataChatMediaMessageRepository(context: container.mainContext)
            let updated = try media.save(
                event: event, message: message, attachments: [photo], expectedConversation: conversation
            )
            XCTAssertEqual(updated.lastReadAt, message.updatedAt)
        }

        let container = try EverlyModelContainerFactory.make(storage: storage)
        let context = container.mainContext
        let repository = SwiftDataConversationRepository(context: context)
        let history = try repository.fetchHistoryPage(conversationID: conversation.id, before: nil, limit: 50)
        XCTAssertEqual(try repository.chatEvents(for: history.messages), [message.id: event])
        XCTAssertEqual(try SwiftDataAttachmentRepository(context: context).fetchAttachments(messageID: message.id), [photo])

        var wrongConversation = message
        wrongConversation.conversationID = "different-conversation"
        XCTAssertTrue(try repository.chatEvents(for: [wrongConversation]).isEmpty)

        let delete = SwiftDataChatContentDeletionRepository(context: context)
        let photoPlan = try delete.makePlan(scope: .attachments([photo.id]))
        XCTAssertEqual(photoPlan.mediaRelativePaths, [photo.relativePath])
        try delete.apply(photoPlan, updating: nil)
        let remaining = try repository.fetchMessages(conversationID: conversation.id)
        XCTAssertEqual(try repository.chatEvents(for: remaining), [message.id: event])
        XCTAssertTrue(try SwiftDataAttachmentRepository(context: context).fetchAttachments(messageID: message.id).isEmpty)

        let messagePlan = try delete.makePlan(scope: .message(conversationID: conversation.id, messageID: message.id))
        try delete.apply(messagePlan, updating: nil)
        XCTAssertTrue(try repository.chatEvents(for: [message]).isEmpty)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ChatEventRecord>()), 0)
    }

    func testGroupEventRejectsStaleRosterAndUsesOriginalAudience() throws {
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        let context = container.mainContext
        let repository = SwiftDataConversationRepository(context: context)
        let media = SwiftDataChatMediaMessageRepository(context: context)
        let original = makeConversation(kind: .group, participants: ["a", "b"])
        try repository.save(original)
        let event = ChatEvent(kind: .invitation, selectedDate: .now)
        let message = makeMessage(id: "event", in: original)
        var changed = original
        changed.participantIDs = ["a", "c"]
        changed.participantOrder = changed.participantIDs
        try repository.save(changed)
        XCTAssertThrowsError(try media.save(event: event, message: message, attachments: [], expectedConversation: original))
        XCTAssertTrue(try repository.fetchMessages(conversationID: original.id).isEmpty)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ChatEventRecord>()), 0)
        try repository.save(original)
        _ = try media.save(event: event, message: message, attachments: [], expectedConversation: original)
        XCTAssertEqual(try repository.fetchSharedGroupMessages(
            conversationID: original.id, participantIDs: ["a", "b"], candidateIDs: [message.id]
        ), [message])
        try repository.save(changed)
        XCTAssertTrue(try repository.fetchSharedGroupMessages(
            conversationID: original.id, participantIDs: ["a", "c"], candidateIDs: [message.id]
        ).isEmpty)

        let localData = SwiftDataLocalDataRepository(context: context)
        try localData.apply(localData.makeDeletionPlan(categories: [.chats], deletesAllBusinessData: false))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ChatEventRecord>()), 0)
    }

    func testKeepsakeDeduplicatesValidSourcesAndFollowsSourceDeletion() throws {
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        let context = container.mainContext
        let repository = SwiftDataConversationRepository(context: context)
        let media = SwiftDataChatMediaMessageRepository(context: context)
        let keepsakes = SwiftDataChatKeepsakeRepository(context: context)
        let conversation = makeConversation()
        try repository.save(conversation)

        let event = ChatEvent(kind: .birthday, selectedDate: .now)
        let eventMessage = makeMessage(id: "saved-event", in: conversation)
        let eventSource = ConversationHistoryFocus(conversationID: conversation.id, messageID: eventMessage.id)
        _ = try media.save(event: event, message: eventMessage, attachments: [], expectedConversation: conversation)
        XCTAssertThrowsError(try keepsakes.save(.init(conversationID: "other", messageID: eventMessage.id)))
        try keepsakes.save(eventSource)
        try keepsakes.save(eventSource)
        XCTAssertEqual(try keepsakes.list().map(\.id), [eventMessage.id])

        let localData = SwiftDataLocalDataRepository(context: context)
        try localData.apply(localData.makeDeletionPlan(categories: [.moments], deletesAllBusinessData: false))
        XCTAssertEqual(try keepsakes.list().map(\.id), [eventMessage.id])

        try keepsakes.remove(eventSource)
        XCTAssertTrue(try keepsakes.list().isEmpty)
        XCTAssertEqual(try repository.chatEvents(for: [eventMessage]), [eventMessage.id: event])

        var imageOnly = makeMessage(id: "image-message", in: conversation)
        imageOnly.text = ""
        let photo = makePhoto(messageID: imageOnly.id)
        imageOnly.attachmentIDs = [photo.id]
        _ = try media.save(message: imageOnly, attachments: [photo], marksRead: true)
        try keepsakes.save(.init(conversationID: conversation.id, messageID: imageOnly.id))
        try keepsakes.save(eventSource)
        XCTAssertEqual(Set(try keepsakes.list().map(\.id)), [eventMessage.id, imageOnly.id])

        let deletion = SwiftDataChatContentDeletionRepository(context: context)
        let photoPlan = try deletion.makePlan(scope: .attachments([photo.id]))
        try deletion.apply(photoPlan, updating: nil)
        XCTAssertEqual(try keepsakes.list().map(\.id), [eventMessage.id])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<KeepsakeReferenceRecord>()), 1)

        let eventPlan = try deletion.makePlan(scope: .message(conversationID: conversation.id, messageID: eventMessage.id))
        try deletion.apply(eventPlan, updating: nil)
        XCTAssertTrue(try keepsakes.list().isEmpty)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<KeepsakeReferenceRecord>()), 0)
    }

    func testTravelBookmarkSurvivesStoreReopenAndRemovalPreservesMemory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) } // Temporary test store.
        let storage = EverlyStorageLocation(applicationSupportURL: root)
        try FileManager.default.createDirectory(at: storage.directory, withIntermediateDirectories: true)
        let conversation = makeConversation()
        let message = makeMessage(id: "travel", in: conversation)
        let event = ChatEvent(kind: .trip, selectedDate: .now)
        let source = ConversationHistoryFocus(conversationID: conversation.id, messageID: message.id)
        let memory = EverlyMemory(
            id: "internal-memory", characterID: "a", conversationID: conversation.id, kind: .event,
            title: "Internal memory", detail: "Private fixture", occurredAt: nil,
            createdAt: message.createdAt, updatedAt: message.updatedAt
        )
        do {
            let container = try EverlyModelContainerFactory.make(storage: storage)
            let context = container.mainContext
            try SwiftDataConversationRepository(context: context).save(conversation)
            _ = try SwiftDataChatMediaMessageRepository(context: context).save(
                event: event, message: message, attachments: [], expectedConversation: conversation
            )
            try SwiftDataMemoryRepository(context: context).save(memory)
            let bookmarks = SwiftDataChatKeepsakeRepository(context: context)
            try bookmarks.save(source)
            try bookmarks.save(source)
        }

        let container = try EverlyModelContainerFactory.make(storage: storage)
        let context = container.mainContext
        let bookmarks = SwiftDataChatKeepsakeRepository(context: context)
        let repository = SwiftDataConversationRepository(context: context)
        XCTAssertEqual(try bookmarks.list().map(\.source), [source])
        XCTAssertEqual(try repository.chatEvents(for: [message]), [message.id: event])
        try bookmarks.remove(source)
        XCTAssertTrue(try bookmarks.list().isEmpty)
        XCTAssertEqual(try repository.chatEvents(for: [message]), [message.id: event])
        XCTAssertEqual(try SwiftDataMemoryRepository(context: context).fetchMemories(characterID: "a"), [memory])
    }

    func testCivilDateIsStableAndTitleMustBeBounded() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 20)))
        let event = ChatEvent(kind: .birthday, selectedDate: day, calendar: calendar)
        calendar.timeZone = .gmt
        XCTAssertEqual(calendar.dateComponents([.year, .month, .day], from: event.day),
                       DateComponents(year: 2026, month: 11, day: 20))
        XCTAssertNil(ChatEvent(kind: .birthday, storedDay: event.day.addingTimeInterval(1)))
        XCTAssertEqual(ChatEvent.normalizedTitle("  Birthday  "), "Birthday")
        XCTAssertNil(ChatEvent.normalizedTitle("  "))
        XCTAssertNil(ChatEvent.normalizedTitle(String(repeating: "界", count: ChatEvent.maximumTitleLength + 1)))
    }

    private func makeConversation(
        kind: EverlyConversationKind = .direct, participants: [String] = ["a"]
    ) -> EverlyConversation {
        EverlyConversation(
            id: "conversation", title: "Conversation", kind: kind, participantIDs: participants,
            participantOrder: participants, groupReplyMode: .automatic, selectedResponderID: nil,
            generatesVoiceReplies: false, isPinned: false, lastReadAt: nil,
            createdAt: Date(timeIntervalSinceReferenceDate: 100), updatedAt: Date(timeIntervalSinceReferenceDate: 100)
        )
    }

    private func makeMessage(id: String, in conversation: EverlyConversation) -> EverlyMessage {
        EverlyMessage(
            id: id, conversationID: conversation.id, senderID: EverlyUserProfile.currentUserID, senderName: "User",
            role: .user, text: "Shared event", status: .sent, errorCode: nil, attachmentIDs: [],
            replacesMessageID: nil, createdAt: conversation.createdAt, updatedAt: conversation.updatedAt
        )
    }

    private func makePhoto(messageID: String) -> EverlyAttachment {
        EverlyAttachment(
            id: "photo", messageID: messageID, momentID: nil, kind: .image, relativePath: "images/photo.png",
            thumbnailRelativePath: nil, mimeType: "image/png", transcript: nil, byteCount: 8,
            createdAt: Date(timeIntervalSinceReferenceDate: 100)
        )
    }
}
