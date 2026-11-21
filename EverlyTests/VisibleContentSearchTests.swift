import SwiftData
import XCTest
@testable import Everly

@MainActor
final class VisibleContentSearchTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    func testSearchExcludesInternalRecordsAndRechecksVisibility() async throws {
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        let context = container.mainContext
        seedConversation(context)
        insertMessage(context, id: "visible", text: "Café secret label")
        insertMessage(context, id: "hidden-system", text: "secret label", role: .system)
        insertMessage(context, id: "hidden-orphan", text: "secret label", conversation: "orphan")
        insertMessage(context, id: "hidden-draft", text: "secret label", status: .sending)
        let memory = MemoryRecord(memory: EverlyMemory(
            id: "hidden-memory", characterID: "character", conversationID: "conversation", kind: .event,
            title: "secret label", detail: "Internal detail", occurredAt: nil, createdAt: now, updatedAt: now
        ))
        context.insert(memory)
        let publicPost = insertMoment(context, id: "saved", author: "character", visibility: .everyone)
        _ = insertMoment(context, id: "private-other", author: "character", visibility: .privateOnly)
        _ = insertMoment(context, id: "saved-by-other", author: "character", visibility: .everyone, bookmarkActor: "other-user")
        try context.save()

        let repository = SwiftDataVisibleContentRepository(context: context)
        let search = VisibleContentSearchService(repository: repository)
        let result = try await search.search(query: .init(text: "secret label"), after: .start)
        XCTAssertEqual(Set(result.items.map(\.id)), [
            .message(conversationID: "conversation", messageID: "visible"), .savedMoment("saved")
        ])
        let person = try await search.search(query: .init(text: "Sender", field: .person), after: .start)
        XCTAssertEqual(person.items.map(\.id), [.message(conversationID: "conversation", messageID: "visible")])
        for (term, field): (String, VisibleSearchField) in [("Xi’an", .place), ("Excited", .mood), ("hike", .event)] {
            let result = try await search.search(query: .init(text: term, field: field), after: .start)
            XCTAssertEqual(result.items.map(\.id), [.savedMoment("saved")])
        }
        let onDay = DateInterval(start: now, duration: 86_400)
        let dateHits = try await search.search(query: .init(text: "cafe", kind: .text, day: onDay), after: .start)
        XCTAssertEqual(dateHits.items.map(\.id), [.message(conversationID: "conversation", messageID: "visible")])
        let previousDay = DateInterval(start: now.addingTimeInterval(-86_400), end: now)
        let dateExclusion = try await search.search(query: .init(text: "cafe", day: previousDay), after: .start)
        XCTAssertTrue(dateExclusion.items.isEmpty)

        publicPost.visibilityRawValue = SocialVisibility.privateOnly.rawValue
        try context.save()
        XCTAssertNil(try search.content(id: .savedMoment("saved")))
    }

    func testEventFieldSearchMatchesChatEventCardsAndKeepsakePostsOnly() async throws {
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        let context = container.mainContext
        seedConversation(context)
        insertMessage(context, id: "plain", text: "周末一起准备生日礼物清单")
        insertEventCard(context, id: "event-card", text: "妈妈的生日聚会", kind: .birthday)
        _ = insertMoment(context, id: "saved", author: "character", visibility: .everyone)
        try context.save()

        let repository = SwiftDataVisibleContentRepository(context: context)
        let search = VisibleContentSearchService(repository: repository)
        let eventField = try await search.search(query: .init(text: "生日", field: .event), after: .start)
        XCTAssertEqual(eventField.items.map(\.id), [
            .message(conversationID: "conversation", messageID: "event-card")
        ])
        let savedEvent = try await search.search(
            query: .init(text: "hike", kind: .keepsake, field: .event), after: .start
        )
        XCTAssertEqual(savedEvent.items.map(\.id), [.savedMoment("saved")])
        let keepsakeKindExcludesChatCards = try await search.search(
            query: .init(text: "生日", kind: .keepsake, field: .event), after: .start
        )
        XCTAssertTrue(keepsakeKindExcludesChatCards.items.isEmpty)
        let allField = try await search.search(query: .init(text: "生日", kind: .text), after: .start)
        XCTAssertEqual(Set(allField.items.map(\.id)), [
            .message(conversationID: "conversation", messageID: "event-card"),
            .message(conversationID: "conversation", messageID: "plain")
        ])
        let onDay = DateInterval(start: now, duration: 86_400)
        let dated = try await search.search(query: .init(text: "生日", field: .event, day: onDay), after: .start)
        XCTAssertEqual(dated.items.map(\.id), [
            .message(conversationID: "conversation", messageID: "event-card")
        ])

        let cardID = VisibleContentID.message(conversationID: "conversation", messageID: "event-card")
        let card = try XCTUnwrap(search.content(id: cardID))
        XCTAssertEqual(card.eventKind, .birthday)
        let record = try XCTUnwrap(context.fetch(FetchDescriptor<MessageRecord>(
            predicate: #Predicate { $0.id == "event-card" }
        )).first)
        record.text = "改成了一场无关聚会"
        try context.save()
        // Editing the source revokes the stale candidate before it can re-enter results.
        XCTAssertTrue(try repository.currentContents([card]).isEmpty)
        try SwiftDataConversationRepository(context: context).deleteMessage(id: "event-card")
        XCTAssertNil(try search.content(id: cardID))
    }

    func testAttachmentRequiresAReciprocalMessageLinkAndHidesUnrelatedFilename() async throws {
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        let context = container.mainContext
        seedConversation(context)
        insertMessage(context, id: "shown", text: "", attachments: ["file", "forged"])
        insertAttachment(context, id: "file", owner: "shown")
        insertAttachment(context, id: "forged", owner: "someone-else")
        try context.save()

        let search = VisibleContentSearchService(repository: SwiftDataVisibleContentRepository(context: context))
        let result = try await search.search(query: .init(text: ".pdf", kind: .file), after: .start)
        let fileID = VisibleContentID.attachment(conversationID: "conversation", messageID: "shown", attachmentID: "file")
        XCTAssertEqual(result.items.map(\.id), [fileID])
        let rows = try context.fetch(FetchDescriptor<MessageRecord>())
        try XCTUnwrap(rows.first).attachmentIDs = ["forged"]
        try context.save()
        XCTAssertNil(try search.content(id: fileID))
    }

    func testFocusedHistoryUsesBoundedNeighborsAndRejectsInvalidSources() throws {
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        let context = container.mainContext
        seedConversation(context)
        for index in 0..<100 {
            insertMessage(context, id: String(format: "message-%03d", index), text: "Test note")
        }
        insertMessage(context, id: "message-050-hidden", text: "Hidden", role: .system)
        insertMessage(context, id: "message-050-pending", text: "Pending", status: .sending)
        insertMessage(context, id: "other-message", text: "Other", conversation: "other")
        try context.save()

        let repository = SwiftDataConversationRepository(context: context)
        let focus = ConversationHistoryFocus(conversationID: "conversation", messageID: "message-050")
        let page = try XCTUnwrap(repository.fetchHistory(around: focus))
        XCTAssertEqual(page.map(\.id), (26...74).map { String(format: "message-%03d", $0) })
        for id in ["message-050-hidden", "message-050-pending", "other-message"] {
            XCTAssertNil(try repository.fetchHistory(around: .init(conversationID: "conversation", messageID: id)))
        }
        XCTAssertNil(try repository.fetchHistory(around: .init(conversationID: "other", messageID: "other-message")))
        try repository.deleteMessage(id: focus.messageID)
        XCTAssertNil(try repository.fetchHistory(around: focus))
    }

    func testPagingFindsTiedOlderMessagesAndSemanticUsesVectors() async throws {
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        let context = container.mainContext
        seedConversation(context)
        for index in 0..<173 {
            insertMessage(context, id: String(format: "z-%03d", index), text: "Unrelated message")
        }
        insertMessage(context, id: "a", text: "rainfall")
        try context.save()

        let repository = SwiftDataVisibleContentRepository(context: context)
        let search = VisibleContentSearchService(repository: repository, embedding: SearchTestEmbedding())
        let keyword = try await search.search(query: .init(text: "rainfall"), after: .start)
        XCTAssertTrue(keyword.items.isEmpty)
        XCTAssertTrue(keyword.next.hasMore)

        let semantic = VisibleSearchQuery(text: "wet weather", mode: .semantic, kind: .text)
        let first = try await search.search(query: semantic, after: .start)
        XCTAssertTrue(first.items.isEmpty)
        let second = try await search.search(query: semantic, after: first.next)
        XCTAssertEqual(second.items.map(\.text), ["rainfall"])
        XCTAssertEqual(second.keywordFallback, .none)
        XCTAssertFalse(second.next.hasMore)

        let unavailable = VisibleContentSearchService(repository: repository, embedding: SearchTestEmbedding(available: false))
        let fallback = try await unavailable.search(query: .init(text: "rainfall", mode: .semantic), after: keyword.next)
        XCTAssertEqual(fallback.keywordFallback, .complete)
        XCTAssertEqual(fallback.items.map(\.text), ["rainfall"])
    }

    func testSemanticSearchKeepsLiteralMatchesWhenSomeSourcesCannotBeEmbedded() async throws {
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        let context = container.mainContext
        seedConversation(context)
        insertMessage(context, id: "semantic", text: "rainfall")
        insertMessage(context, id: "literal", text: "散步前查看 wet weather 报告")
        insertMessage(context, id: "zero-score", text: "wet weather 的代号")
        insertMessage(context, id: "hidden", text: "散步前查看 wet weather 报告", role: .system)
        insertMessage(context, id: "unrelated", text: "散步")
        try context.save()

        let search = VisibleContentSearchService(
            repository: SwiftDataVisibleContentRepository(context: context), embedding: SearchTestEmbedding()
        )
        let page = try await search.search(query: .init(text: "wet weather", mode: .semantic), after: .start)
        let ids = page.items.map(\.id)
        XCTAssertEqual(ids.first, .message(conversationID: "conversation", messageID: "semantic"))
        XCTAssertEqual(Set(ids.dropFirst()), [
            .message(conversationID: "conversation", messageID: "literal"),
            .message(conversationID: "conversation", messageID: "zero-score")
        ])
        XCTAssertEqual(page.keywordFallback, .partial)
    }

    func testSystemSemanticSearchRankingSamples() async throws {
        struct Sample: Sendable {
            let language: String
            let topic: String
            let query: String
            let relevant: String
            let nearby: String
            let unrelated: String

            init(_ language: String, _ topic: String, _ query: String, _ relevant: String, _ nearby: String, _ unrelated: String) {
                self.language = language
                self.topic = topic
                self.query = query
                self.relevant = relevant
                self.nearby = nearby
                self.unrelated = unrelated
            }
        }

        let samples = [
            Sample("en", "bike", "How do I repair a flat tire on my bicycle?",
                   "Inflate the punctured bike wheel after applying a rubber patch.",
                   "Lower the saddle before lending your bike to a shorter rider.",
                   "A violin concert begins at the opera house."),
            Sample("en", "plants", "How can I stop the leaves on my houseplant from turning yellow?",
                   "Let the soil dry between waterings to prevent root rot.",
                   "Move the pot closer to a window so new shoots get more light.",
                   "We reserved three seats on the evening ferry."),
            Sample("en", "meeting", "When will the group get together after work?",
                   "Everyone agreed to meet on Friday evening at six.",
                   "The office kitchen closes at five for cleaning.",
                   "Rinse the rice before you put it in the cooker."),
            Sample("en", "savings", "Where should I put money for unexpected expenses?",
                   "Keep an emergency fund in an accessible savings account.",
                   "Use the rewards card to earn points on groceries.",
                   "Early spring is a good time to prune the apple tree."),
            Sample("zh-Hans", "rain", "没有雨伞时如何避免被淋湿？",
                   "下大雨时可以穿防水雨衣出门。",
                   "雨天过马路时记得留意路面的积水。",
                   "天文望远镜可以观测土星的光环。"),
            Sample("zh-Hans", "plants", "怎么处理盆栽叶子发黄的问题？",
                   "减少浇水频率，等泥土干透后再补水，以防烂根。",
                   "把花盆挪到窗边，新芽需要更多阳光。",
                   "我们订了三张夜间渡轮的船票。"),
            Sample("zh-Hans", "meeting", "下班之后大家打算几点碰面？",
                   "我们约好了周五傍晚六点见。",
                   "办公室厨房下午五点关闭清扫。",
                   "煮饭之前先把米洗干净。"),
            Sample("zh-Hans", "savings", "应付突发开销的钱应该放在哪里？",
                   "应急资金存在随时能取的储蓄账户里。",
                   "平时买日用品可以使用积分信用卡。",
                   "初春适合修剪苹果树的枝条。"),
            Sample("zh-Hant", "rain", "沒有雨傘時如何避免被淋濕？",
                   "下大雨時可以穿防水雨衣出門。",
                   "雨天過馬路時記得留意路面的積水。",
                   "天文望遠鏡可以觀測土星的光環。"),
            Sample("zh-Hant", "plants", "怎麼處理盆栽葉子發黃的問題？",
                   "減少澆水頻率，等泥土乾透後再補水，以防爛根。",
                   "把花盆挪到窗邊，新芽需要更多陽光。",
                   "我們訂了三張夜間渡輪的船票。"),
            Sample("zh-Hant", "meeting", "下班之後大家打算幾點碰面？",
                   "我們約好了週五傍晚六點見。",
                   "辦公室廚房下午五點關閉清掃。",
                   "煮飯之前先把米洗乾淨。"),
            Sample("zh-Hant", "savings", "應付突發開銷的錢應該放在哪裡？",
                   "應急資金存在隨時能取的儲蓄帳戶裡。",
                   "平時買日用品可以使用積分信用卡。",
                   "初春適合修剪蘋果樹的枝條。")
        ]

        for sample in samples {
            let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
            let context = container.mainContext
            seedConversation(context)
            insertMessage(context, id: "relevant", text: sample.relevant)
            insertMessage(context, id: "nearby", text: sample.nearby)
            insertMessage(context, id: "unrelated", text: sample.unrelated)
            try context.save()

            let search = VisibleContentSearchService(repository: SwiftDataVisibleContentRepository(context: context))
            let keyword = try await search.search(query: .init(text: sample.query, kind: .text), after: .start)
            XCTAssertTrue(keyword.items.isEmpty)
            let semantic = try await search.search(
                query: .init(text: sample.query, mode: .semantic, kind: .text), after: .start
            )
            let ids = semantic.items.compactMap { item -> String? in
                guard case let .message(_, id) = item.id else { return nil }
                return id
            }
            // App assets and ranking can vary with the simulator/device OS. Record only fixture IDs.
            let result = semantic.keywordFallback == .complete ? "keyword fallback" : ids.joined(separator: ",")
            print("System search sample \(sample.language) \(sample.topic): \(result)")
            let canEmbedBody = await Task.detached {
                let provider = NaturalLanguageDocumentEmbedding(prefersChineseWordEmbeddings: true)
                guard let model = provider.model(for: sample.query) else { return false }
                return model.vector(for: sample.query) != nil
                    && model.acceptsQuery(sample.relevant) && model.vector(for: sample.relevant) != nil
            }.value
            if canEmbedBody {
                XCTAssertEqual(semantic.keywordFallback, .none, "\(sample.language) \(sample.topic)")
            }
        }
    }

    func testV11DiskMigrationAndReopenReuseVectorsForTheSameModelRevision() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            // The isolated store may already have been removed by test cleanup.
            try? FileManager.default.removeItem(at: root)
        }
        let location = EverlyStorageLocation(applicationSupportURL: root)
        try FileManager.default.createDirectory(at: location.directory, withIntermediateDirectories: true)
        let query = VisibleSearchQuery(text: "wet weather", mode: .semantic, kind: .text)
        let messageID = VisibleContentID.message(conversationID: "conversation", messageID: "seed")
        do {
            let schema = Schema(versionedSchema: EverlySchemaV11.self)
            let configuration = ModelConfiguration("Everly", schema: schema, url: location.database, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [configuration])
            seedConversation(container.mainContext)
            insertMessage(container.mainContext, id: "seed", text: "rainfall")
            try container.mainContext.save()
        }
        do {
            let container = try EverlyModelContainerFactory.make(storage: location)
            let context = container.mainContext
            let repository = SwiftDataVisibleContentRepository(context: context)
            let usage = SwiftDataLocalDataRepository(context: context)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<VisibleContentVectorRecord>()), 0)
            let initialUsage = try usage.usageEstimate().chats
            let search = VisibleContentSearchService(repository: repository, embedding: SearchTestEmbedding())
            let result = try await search.search(query: query, after: .start)
            XCTAssertEqual(result.items.map(\.id), [messageID])
            let row = try XCTUnwrap(context.fetch(FetchDescriptor<VisibleContentVectorRecord>()).first)
            XCTAssertGreaterThanOrEqual(try usage.usageEstimate().chats - initialUsage, Int64(row.payloadByteCount))
        }
        let container = try EverlyModelContainerFactory.make(storage: location)
        let context = container.mainContext
        let repository = SwiftDataVisibleContentRepository(context: context)
        // The fixture can embed the query only, so a semantic hit proves a disk cache hit.
        let reused = VisibleContentSearchService(
            repository: repository, embedding: SearchTestEmbedding(embedsSources: false)
        )
        let reusedResult = try await reused.search(query: query, after: .start)
        XCTAssertEqual(reusedResult.items.map(\.id), [messageID])
        XCTAssertEqual(reusedResult.keywordFallback, .none)
        let incompatible = VisibleContentSearchService(
            repository: repository, embedding: SearchTestEmbedding(revision: 2, embedsSources: false)
        )
        let incompatibleResult = try await incompatible.search(query: query, after: .start)
        XCTAssertTrue(incompatibleResult.items.isEmpty)
        XCTAssertEqual(incompatibleResult.keywordFallback, .complete)

        let revised = VisibleContentSearchService(repository: repository, embedding: SearchTestEmbedding(revision: 2))
        let rebuilt = try await revised.search(query: query, after: .start)
        XCTAssertEqual(rebuilt.items.map(\.id), [messageID])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VisibleContentVectorRecord>()), 1)

        // Directly modifying the fixture simulates a source change independent of index cleanup.
        let record = try XCTUnwrap(context.fetch(FetchDescriptor<MessageRecord>()).first)
        record.text = "Unrelated message"
        try context.save()
        let updated = try await incompatible.search(query: query, after: .start)
        XCTAssertTrue(updated.items.isEmpty)
        XCTAssertEqual(updated.keywordFallback, .complete)
    }

    func testBranchEditAndAttachmentDeletionClearVectorsAndRejectLateWrites() async throws {
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        let context = container.mainContext
        seedConversation(context)
        insertMessage(context, id: "message", text: "rainfall", attachments: ["file"])
        insertAttachment(context, id: "file", owner: "message")
        try context.save()
        let repository = SwiftDataVisibleContentRepository(context: context)
        let search = VisibleContentSearchService(repository: repository, embedding: SearchTestEmbedding())
        let query = VisibleSearchQuery(text: "wet weather", mode: .semantic)
        let original = try await search.search(query: query, after: .start)
        let message = try XCTUnwrap(original.items.first { $0.kind == .text })
        let messagePayload = try XCTUnwrap(repository.vectorPayloads(for: [message], field: .all)[message.id])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VisibleContentVectorRecord>()), 2)

        let conversation = SwiftDataConversationRepository(context: context)
        let deletion = SwiftDataChatContentDeletionRepository(context: context)
        var edited = try XCTUnwrap(conversation.fetchMessages(conversationID: "conversation").first)
        edited.text = "A revised rainfall sentence"
        let plan = try deletion.makePlan(scope: .branch(
            conversationID: edited.conversationID, boundary: edited.createdAt, includesBoundary: false
        ))
        try deletion.apply(plan, updating: edited)
        try repository.saveVectors([.init(source: message, payload: messagePayload)], field: .all)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VisibleContentVectorRecord>()), 0)

        _ = try await search.search(query: query, after: .start)
        let attachmentID = VisibleContentID.attachment(conversationID: "conversation", messageID: edited.id, attachmentID: "file")
        let attachment = try XCTUnwrap(repository.content(id: attachmentID))
        let attachmentPayload = try XCTUnwrap(repository.vectorPayloads(for: [attachment], field: .all)[attachmentID])
        try SwiftDataAttachmentRepository(context: context).deleteAttachment(id: "file")
        try repository.saveVectors([.init(source: attachment, payload: attachmentPayload)], field: .all)
        XCTAssertNil(try repository.content(id: attachmentID))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VisibleContentVectorRecord>()), 1)
        try conversation.deleteConversation(id: "conversation")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VisibleContentVectorRecord>()), 0)
    }

    func testUnbookmarkAndChatCategoryCleanupRevokeOnlyTheirIndexEntries() async throws {
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        let context = container.mainContext
        seedConversation(context)
        insertMessage(context, id: "message", text: "rainfall")
        _ = insertMoment(context, id: "saved", author: "character", visibility: .everyone)
        try context.save()
        let repository = SwiftDataVisibleContentRepository(context: context)
        let search = VisibleContentSearchService(repository: repository, embedding: SearchTestEmbedding())
        let query = VisibleSearchQuery(text: "wet weather", mode: .semantic)
        let momentID = VisibleContentID.savedMoment("saved")
        _ = try await search.search(query: query, after: .start)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VisibleContentVectorRecord>()), 2)
        let moment = try XCTUnwrap(repository.content(id: momentID))
        let payload = try XCTUnwrap(repository.vectorPayloads(for: [moment], field: .all)[momentID])

        let data = SwiftDataLocalDataRepository(context: context)
        try data.apply(data.makeDeletionPlan(categories: [.chats], deletesAllBusinessData: false))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VisibleContentVectorRecord>()), 1)
        XCTAssertEqual(try repository.vectorPayloads(for: [moment], field: .all)[momentID], payload)

        try SwiftDataMomentRepository(context: context).deleteReaction(id: "reaction-saved")
        try repository.saveVectors([.init(source: moment, payload: payload)], field: .all)
        XCTAssertNil(try repository.content(id: momentID))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VisibleContentVectorRecord>()), 0)
    }

    private func seedConversation(_ context: ModelContext) {
        context.insert(ConversationRecord(conversation: EverlyConversation(
            id: "conversation", title: "Local conversation", kind: .direct, participantIDs: ["character"],
            participantOrder: ["character"], groupReplyMode: .automatic, selectedResponderID: nil,
            generatesVoiceReplies: false, isPinned: false, lastReadAt: nil, createdAt: now, updatedAt: now
        )))
    }

    private func insertMessage(
        _ context: ModelContext, id: String, text: String, conversation: String = "conversation",
        role: ChatRole = .user, status: MessageStatus = .sent, attachments: [String] = []
    ) {
        context.insert(MessageRecord(message: EverlyMessage(
            id: id, conversationID: conversation, senderID: EverlyUserProfile.currentUserID, senderName: "Sender",
            role: role, text: text, status: status, errorCode: nil, attachmentIDs: attachments,
            replacesMessageID: nil, createdAt: now, updatedAt: now
        )))
    }

    private func insertEventCard(
        _ context: ModelContext, id: String, text: String,
        kind: ChatEvent.Kind, conversation: String = "conversation"
    ) {
        let message = EverlyMessage(
            id: id, conversationID: conversation, senderID: EverlyUserProfile.currentUserID,
            senderName: "Sender", role: .user, text: text, status: .sent, errorCode: nil,
            attachmentIDs: [], replacesMessageID: nil, createdAt: now, updatedAt: now
        )
        context.insert(MessageRecord(message: message))
        context.insert(ChatEventRecord(event: ChatEvent(kind: kind, selectedDate: now), message: message))
    }

    private func insertMoment(
        _ context: ModelContext, id: String, author: String, visibility: SocialVisibility,
        bookmarkActor: String = EverlyUserProfile.currentUserID
    ) -> MomentRecord {
        let record = MomentRecord(moment: EverlyMoment(
            id: id, authorID: author, text: "A hike and a secret label", visibility: visibility,
            city: "Xi’an", mood: "Excited", imageAttachmentIDs: [], isGenerated: false, createdAt: now, updatedAt: now
        ))
        context.insert(record)
        context.insert(MomentReactionRecord(reaction: EverlyMomentReaction(
            id: "reaction-\(id)", momentID: id, actorID: bookmarkActor, kind: .bookmark, createdAt: now
        )))
        return record
    }

    private func insertAttachment(_ context: ModelContext, id: String, owner: String) {
        context.insert(AttachmentRecord(attachment: EverlyAttachment(
            id: id, messageID: owner, momentID: nil, kind: .file,
            relativePath: "Files/\(UUID().uuidString).pdf", thumbnailRelativePath: nil,
            mimeType: "application/pdf", transcript: nil, byteCount: 2, createdAt: now
        )))
        context.insert(DocumentAttachmentRecord(.init(
            attachmentID: id, originalFilename: "\(id).pdf", format: .pdf, importedAt: now
        )))
    }
}

private struct SearchTestEmbedding: DocumentEmbeddingProviding {
    var available = true
    var revision = 1
    var embedsSources = true

    func model(for documentSample: String) -> (any DocumentEmbeddingModel)? {
        available ? Model(revision: revision, embedsSources: embedsSources) : nil
    }

    private struct Model: DocumentEmbeddingModel {
        let revision: Int
        let embedsSources: Bool

        var signature: DocumentEmbeddingSignature {
            DocumentEmbeddingSignature(model: "test", language: "en", revision: revision, dimension: 2)
        }

        func acceptsQuery(_ text: String) -> Bool { !text.contains("散步") }

        func vector(for text: String) -> [Float]? {
            if text == "wet weather" { return [1, 0] }
            guard embedsSources else { return nil }
            return text.contains("rainfall") ? [1, 0] : [0, 1]
        }
    }
}
