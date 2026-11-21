import SwiftData
import XCTest
@testable import Everly

@MainActor
final class ChatExcerptTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_790_000_000)
    private let source = ConversationHistoryFocus(conversationID: "private", messageID: "original")
    private let shareableText = "We agreed to meet on Friday."
    private let privateText = "This line stays in the private chat."

    func testV13GroupMessagesWithoutAudienceStayVisibleAfterMigrationAndReopen() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            // The isolated directory can already have been removed by test cleanup.
            try? FileManager.default.removeItem(at: root)
        }
        let storage = EverlyStorageLocation(applicationSupportURL: root)
        try FileManager.default.createDirectory(at: storage.directory, withIntermediateDirectories: true)
        let legacy = EverlyMessage(
            id: "legacy-message", conversationID: "group", senderID: EverlyUserProfile.currentUserID,
            senderName: "User", role: .user, text: "Earlier message", status: .sent, errorCode: nil,
            attachmentIDs: [], replacesMessageID: nil, createdAt: date, updatedAt: date
        )
        do {
            let schema = Schema(versionedSchema: EverlySchemaV13.self)
            let configuration = ModelConfiguration("Everly", schema: schema, url: storage.database, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [configuration])
            try seed(container.mainContext)
            container.mainContext.insert(MessageRecord(message: legacy))
            try container.mainContext.save()
        }
        let publishedID: String
        do {
            let container = try EverlyModelContainerFactory.make(storage: storage)
            let context = container.mainContext
            let conversations = SwiftDataConversationRepository(context: context)
            XCTAssertEqual(try conversations.fetchMessages(conversationID: "group"), [legacy])
            XCTAssertTrue(try conversations.fetchSharedGroupMessages(
                conversationID: "group", participantIDs: ["a", "b"], candidateIDs: nil
            ).isEmpty)
            let excerpts = SwiftDataChatExcerptRepository(context: context)
            let draft = try excerpts.prepare(source: source)
            let destination = try XCTUnwrap(draft.destinations.first)
            publishedID = try excerpts.publish(
                draft: draft, destination: destination, excerpt: shareableText, userName: "User"
            ).message.id
        }
        let container = try EverlyModelContainerFactory.make(storage: storage)
        let context = container.mainContext
        let repository = SwiftDataConversationRepository(context: context)
        var group = try XCTUnwrap(repository.conversation(id: "group"))
        XCTAssertEqual(try repository.fetchSharedGroupMessages(
            conversationID: group.id, participantIDs: ["a", "b"], candidateIDs: nil
        ).map(\.id), [publishedID])
        group.participantIDs.append("c")
        group.participantOrder = group.participantIDs
        try repository.save(group)
        XCTAssertTrue(try repository.fetchSharedGroupMessages(
            conversationID: group.id, participantIDs: ["a", "b", "c"], candidateIDs: nil
        ).isEmpty)
        XCTAssertEqual(try repository.fetchMessages(conversationID: group.id).map(\.id), [legacy.id, publishedID])
        try repository.deleteMessage(id: publishedID)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<GroupMessageAudienceRecord>()), 0)
    }

    func testDiskMigrationPublicationAndSourceBranchEdit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            // The isolated directory can already have been removed by test cleanup.
            try? FileManager.default.removeItem(at: root)
        }
        let storage = EverlyStorageLocation(applicationSupportURL: root)
        try FileManager.default.createDirectory(at: storage.directory, withIntermediateDirectories: true)
        do {
            let schema = Schema(versionedSchema: EverlySchemaV12.self)
            let configuration = ModelConfiguration("Everly", schema: schema, url: storage.database, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [configuration])
            try seed(container.mainContext)
        }
        let messageID: String
        do {
            let container = try EverlyModelContainerFactory.make(storage: storage)
            let context = container.mainContext
            let repository = SwiftDataChatExcerptRepository(context: context)
            let draft = try repository.prepare(source: source)
            let group = try XCTUnwrap(draft.destinations.first)
            XCTAssertEqual(draft.destinations.count, 1)
            XCTAssertEqual(group.members.map(\.id), ["a", "b"])
            let published = try repository.publish(draft: draft, destination: group, excerpt: shareableText, userName: "User")
            messageID = published.message.id
            XCTAssertEqual(published.message.role, .user)
            XCTAssertTrue(published.message.attachmentIDs.isEmpty)
            XCTAssertTrue(published.message.text.hasSuffix(shareableText))
            XCTAssertFalse(published.message.text.contains(privateText))
            XCTAssertEqual(published.conversation.lastReadAt, date)
            XCTAssertGreaterThan(published.conversation.updatedAt, date)
            XCTAssertThrowsError(try repository.publish(draft: draft, destination: group, excerpt: shareableText, userName: "User"))
        }
        let container = try EverlyModelContainerFactory.make(storage: storage)
        let context = container.mainContext
        let conversation = SwiftDataConversationRepository(context: context)
        let link = try XCTUnwrap(context.fetch(FetchDescriptor<ChatExcerptRecord>()).first)
        XCTAssertEqual(link.id, messageID)
        XCTAssertEqual(link.sourceConversationID, source.conversationID)
        XCTAssertEqual(link.sourceMessageID, source.messageID)
        XCTAssertEqual(link.sourceVersion, date)
        var edited = try XCTUnwrap(conversation.fetchMessages(conversationID: source.conversationID)
            .first { $0.id == source.messageID })
        edited.text = "Changed content."
        edited.updatedAt = .now
        let deletion = SwiftDataChatContentDeletionRepository(context: context)
        let scope = ChatContentDeletionScope.branch(conversationID: source.conversationID, boundary: date, includesBoundary: false)
        try deletion.apply(deletion.makePlan(scope: scope), updating: edited)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ChatExcerptRecord>()), 0)
        XCTAssertEqual(try conversation.fetchMessages(conversationID: "group").map(\.id), [messageID])
    }

    func testPublicationRejectsWrongSourceInvalidExcerptAndChangedAudience() throws {
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        let context = container.mainContext
        try seed(context)
        let repository = SwiftDataChatExcerptRepository(context: context)
        let conversation = SwiftDataConversationRepository(context: context)
        for id in ["system", "pending", "foreign-author", "has-attachment"] {
            XCTAssertThrowsError(try repository.prepare(source: .init(conversationID: source.conversationID, messageID: id)))
        }
        XCTAssertThrowsError(try repository.prepare(source: .init(conversationID: "group", messageID: source.messageID)))
        let draft = try repository.prepare(source: source)
        let group = try XCTUnwrap(draft.destinations.first)
        XCTAssertThrowsError(try repository.publish(draft: draft, destination: group, excerpt: "An invented quote", userName: "User"))
        var storedGroup = try XCTUnwrap(conversation.conversation(id: group.id))
        storedGroup.participantIDs = ["a", "c"]
        storedGroup.participantOrder = ["a", "c"]
        try conversation.save(storedGroup)
        XCTAssertThrowsError(try repository.publish(draft: draft, destination: group, excerpt: shareableText, userName: "User"))

        let newDraft = try repository.prepare(source: source)
        let newGroup = try XCTUnwrap(newDraft.destinations.first)
        var edited = try XCTUnwrap(conversation.fetchMessages(conversationID: source.conversationID).first { $0.id == source.messageID })
        edited.text += " Edited."
        try conversation.save(edited)
        XCTAssertThrowsError(try repository.publish(draft: newDraft, destination: newGroup, excerpt: shareableText, userName: "User"))
        XCTAssertTrue(try conversation.fetchMessages(conversationID: group.id).isEmpty)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ChatExcerptRecord>()), 0)
    }

    func testOnlyPublishedExcerptEntersGroupContextAndChatCleanupRemovesProvenance() throws {
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        let context = container.mainContext
        try seed(context)
        let repository = SwiftDataChatExcerptRepository(context: context)
        let draft = try repository.prepare(source: source)
        let group = try XCTUnwrap(draft.destinations.first)
        let published = try repository.publish(draft: draft, destination: group, excerpt: shareableText, userName: "User")
        let conversation = SwiftDataConversationRepository(context: context)
        let groupMessages = try conversation.fetchMessages(conversationID: group.id)
        let directMessages = try conversation.fetchMessages(conversationID: source.conversationID)
        let responder = character(id: "b")
        let prompt = GroupChatPromptBuilder().messages(context: GroupChatContext(
            conversationID: group.id, character: responder, participants: [character(id: "a"), responder],
            conversationMessages: directMessages + groupMessages, summary: nil,
            userProfile: .empty, lifeDataSummary: nil
        )).map(\.content).joined()
        XCTAssertTrue(prompt.contains(shareableText))
        XCTAssertFalse(prompt.contains(privateText))
        XCTAssertFalse(prompt.contains(source.messageID))
        XCTAssertEqual(groupMessages.map(\.id), [published.message.id])

        let data = SwiftDataLocalDataRepository(context: context)
        try data.apply(data.makeDeletionPlan(categories: [.chats], deletesAllBusinessData: false))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ChatExcerptRecord>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<GroupMessageAudienceRecord>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<MessageRecord>()), 0)
    }

    /// Cross-functional regression for R16/R17: the autonomous social
    /// retelling path must obey the same memory isolation rules as file Q&A —
    /// retelling-derived memories stay internal to their owner, never carry
    /// private chat text, and never recall into the peer's prompt.
    func testSocialRetellingKeepsMemoryIsolationAcrossRolesAndSurfaces() throws {
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        let context = container.mainContext
        try seed(context)
        let event = CharacterSocialEvent(
            id: "retell-event", bondID: CharacterSocialBond.id(for: "a", b: "b"),
            participantIDs: ["a", "b"], kind: .cooperation,
            title: "Shared pottery class", summary: "Cooperation summary",
            occurredAt: date, createdAt: date, updatedAt: date
        )
        try SwiftDataSocialEventEffects.apply(
            event, first: CharacterRecord(character: character(id: "a")),
            second: CharacterRecord(character: character(id: "b")), in: context
        )
        try context.save()

        let memories = SwiftDataMemoryRepository(context: context)
        let memoryA = try XCTUnwrap(try memories.fetchMemories(characterID: "a")
            .first { $0.id == CharacterSocialEvent.memoryID(eventID: event.id, characterID: "a") })
        let memoryB = try XCTUnwrap(try memories.fetchMemories(characterID: "b")
            .first { $0.id == CharacterSocialEvent.memoryID(eventID: event.id, characterID: "b") })
        for memory in [memoryA, memoryB] {
            XCTAssertEqual(memory.visibility, .internalOnly)
            XCTAssertEqual(memory.source, .socialEvent)
            XCTAssertFalse(memory.detail.contains(privateText), "Retelling memories must not carry private chat text.")
        }
        // Bounded retrieval for one character never returns the peer's entry.
        XCTAssertTrue(try memories.searchMemories(
            characterID: "a", keyword: memoryB.detail, kinds: nil, since: nil, limit: 10
        ).isEmpty)
        XCTAssertTrue(try memories.searchMemories(
            characterID: "b", keyword: memoryA.detail, kinds: nil, since: nil, limit: 10
        ).isEmpty)

        let builder = DirectChatPromptBuilder(embedding: nil)
        let topic = EverlyMessage(
            id: "retell-topic", conversationID: "private", senderID: EverlyUserProfile.currentUserID,
            senderName: "User", role: .user, text: "还记得那次合作的手工课吗？", status: .sent,
            errorCode: nil, attachmentIDs: [], replacesMessageID: nil, createdAt: date, updatedAt: date
        )
        for (owner, peer) in [(character(id: "a"), memoryB), (character(id: "b"), memoryA)] {
            let prompt = builder.messages(context: DirectChatContext(
                character: owner,
                conversationMessages: [topic],
                digests: [],
                memories: try memories.fetchMemories(characterID: nil),
                userProfile: .empty,
                lifeDataSummary: nil
            )).map(\.content).joined()
            let owned = owner.id == "a" ? memoryA : memoryB
            XCTAssertTrue(prompt.contains(owned.detail), "The owner recalls the retelling-derived memory.")
            XCTAssertFalse(prompt.contains(peer.detail), "The peer's retelling memory stays out of this prompt.")
            XCTAssertFalse(prompt.contains(privateText))
            XCTAssertFalse(prompt.contains(shareableText))
        }
    }

    private func seed(_ context: ModelContext) throws {
        for id in ["a", "b", "c"] { context.insert(CharacterRecord(character: character(id: id))) }
        for (id, kind, members): (String, EverlyConversationKind, [String]) in [
            ("private", .direct, ["a"]), ("group", .group, ["a", "b"]), ("broken", .group, ["a", "missing"])
        ] {
            context.insert(ConversationRecord(conversation: EverlyConversation(
                id: id, title: id, kind: kind, participantIDs: members, participantOrder: members,
                groupReplyMode: .automatic, selectedResponderID: nil, generatesVoiceReplies: false,
                isPinned: false, lastReadAt: date, createdAt: date, updatedAt: date
            )))
        }
        for (id, role, sender, status, attachments): (String, ChatRole, String, MessageStatus, [String]) in [
            (source.messageID, .user, EverlyUserProfile.currentUserID, .sent, []),
            ("system", .system, "a", .sent, []),
            ("pending", .assistant, "a", .sending, []),
            ("foreign-author", .assistant, "c", .sent, []),
            ("has-attachment", .assistant, "a", .sent, ["file"])
        ] {
            context.insert(MessageRecord(message: EverlyMessage(
                id: id, conversationID: source.conversationID, senderID: sender, senderName: "Sender",
                role: role, text: "\(shareableText) \(privateText)", status: status, errorCode: nil,
                attachmentIDs: attachments, replacesMessageID: nil, createdAt: date, updatedAt: date
            )))
        }
        try context.save()
    }

    private func character(id: String) -> EverlyCharacter {
        EverlyCharacter(
            id: id, name: "Character \(id)", avatarPath: nil, status: "", persona: "", scenario: "",
            firstMessage: "", exampleDialogue: "", systemPrompt: "", lorebookJSON: nil, alternateGreetings: [],
            extensionsJSON: nil, avatarStyle: "blue", isArchived: false, chatModelOverride: nil, ttsVoice: nil,
            proactiveMessagesEnabled: false, proactiveMinimumHours: 8, proactiveMaximumHours: 24,
            nextProactiveMessageAt: nil, momentsEnabled: false, momentMinimumHours: 8, momentMaximumHours: 24,
            nextMomentAt: nil, createdAt: date, updatedAt: date
        )
    }
}
