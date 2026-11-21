import Foundation
import SwiftData
import XCTest
@testable import Everly

final class DirectChatPromptBuilderTests: XCTestCase {
    func testPromptCombinesSummaryRelevantMemoryProfileLifeContextAndOnlyNewMessages() throws {
        // Lexical recall path: embeddings disabled so the selection is
        // deterministic word-overlap; semantic behavior is covered separately.
        let builder = DirectChatPromptBuilder(embedding: nil)
        let digestDate = Date(timeIntervalSince1970: 100)
        let messages = [
            makeMessage(id: "old", text: "摘要前的消息", role: .user, date: digestDate.addingTimeInterval(-1)),
            makeMessage(id: "new", text: "周末还想去爬山", role: .user, date: digestDate.addingTimeInterval(1)),
            makeMessage(id: "failed", text: "失败消息", role: .assistant, status: .failed, date: digestDate.addingTimeInterval(2))
        ]
        let prompt = builder.messages(context: DirectChatContext(
            character: makeCharacter(),
            conversationMessages: messages,
            digests: [ConversationDigest(
                id: "digest",
                conversationID: "conversation",
                text: "此前一起制定了周末计划。",
                coveredUntil: digestDate,
                createdAt: digestDate
            )],
            memories: [
                makeMemory(id: "hiking", title: "喜欢爬山", detail: "用户喜欢周末爬山"),
                makeMemory(id: "coffee", title: "咖啡偏好", detail: "用户常喝拿铁")
            ],
            userProfile: EverlyUserProfile(
                id: EverlyUserProfile.currentUserID,
                nickname: "小满",
                preferredAddress: "小满",
                relationshipPace: "慢热",
                interests: "户外",
                avatarPath: nil,
                updatedAt: .now
            ),
            lifeDataSummary: "今天已走 6000 步"
        ))

        let system = try XCTUnwrap(prompt.first?.content)
        XCTAssertTrue(system.contains("Conversation summary: 此前一起制定了周末计划。"))
        XCTAssertTrue(system.contains("喜欢爬山"))
        XCTAssertFalse(system.contains("咖啡偏好"))
        XCTAssertTrue(system.contains("Name: 小满"))
        XCTAssertTrue(system.contains("Preferred address: 小满"))
        XCTAssertTrue(system.contains("Conversation pace: 慢热"))
        XCTAssertTrue(system.contains("Interests: 户外"))
        XCTAssertTrue(system.contains("Authorized life context: 今天已走 6000 步"))
        XCTAssertEqual(prompt.dropFirst().map(\.content), ["周末还想去爬山"])
    }

    func testRecallFiltersAnotherCharacterEvenIfMarkedShareable() throws {
        var owned = makeMemory(id: "owned", title: "Hiking plan", detail: "Same character from an older chat")
        owned.conversationID = "older-conversation"
        var foreign = makeMemory(id: "foreign", title: "Hiking note", detail: "Other character's detail")
        foreign.conversationID = "unrelated-conversation"
        foreign.characterID = "other-character"
        foreign.visibility = .shareable

        let prompt = DirectChatPromptBuilder(embedding: nil).messages(context: DirectChatContext(
            character: makeCharacter(),
            conversationMessages: [makeMessage(id: "new", text: "Hiking", role: .user, date: .now)],
            digests: [],
            memories: [foreign, owned],
            userProfile: .empty,
            lifeDataSummary: nil
        ))
        let system = try XCTUnwrap(prompt.first?.content)
        XCTAssertTrue(system.contains(owned.detail))
        XCTAssertFalse(system.contains(foreign.detail))
    }

    func testPromptBoundsSingleLongMessageWithoutProviderTokenParameters() throws {
        let longText = String(repeating: "长", count: 20_000)
        let prompt = DirectChatPromptBuilder().messages(context: DirectChatContext(
            character: makeCharacter(),
            conversationMessages: [makeMessage(id: "long", text: longText, role: .user, date: .now)],
            digests: [],
            memories: [],
            userProfile: .empty,
            lifeDataSummary: nil
        ))

        XCTAssertEqual(prompt.count, 2)
        XCTAssertEqual(prompt[1].content.count, 12_000)
    }
}

final class ConversationInsightAnalyzerTests: XCTestCase {
    func testGroupSummaryWirePayloadExcludesPrivateInsightFields() async throws {
        let client = InsightChatClient(result: .success([#"{"summary":"Group recap"}"#]))
        let analyzer = OpenAICompatibleConversationInsightAnalyzer(chatClient: client)
        let message = makeMessage(id: "public", text: "Public group message", role: .user, date: .now)
        _ = try await analyzer.analyze(
            configuration: makeMemoryChatConfiguration(),
            request: ConversationInsightAnalysisRequest(
                character: makeCharacter(), existingSummary: "Earlier group recap",
                recentMessages: [], messagesToSummarize: [message],
                existingMemories: [makeMemory(id: "private", title: "Private fact", detail: "Private detail")],
                confirmedRelationshipKind: .lover, isGroupSummary: true
            )
        )
        let payload = try XCTUnwrap(client.lastMessages.last?.content.data(using: .utf8))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["summary", "transcript"])
        XCTAssertEqual(fields["transcript"] as? [[String: String]], [["speaker": message.senderName, "text": message.text]])
    }

    func testAnalyzerParsesJSONWrappedByProviderText() async throws {
        let json = #"{"summary":"聊过远足。","memories":[{"existing_memory_id":null,"kind":"preference","title":"喜欢远足","detail":"用户喜欢周末远足","occurred_at":null}],"growth_observations":[{"message_id":"p","signal":"promiseKept","quote":"你遵守了约定"}],"forget_memory_ids":["memory-old"]}"#
        let analyzer = OpenAICompatibleConversationInsightAnalyzer(
            chatClient: InsightChatClient(result: .success(["result: ", json]))
        )

        let result = try await analyzer.analyze(
            configuration: makeMemoryChatConfiguration(),
            request: ConversationInsightAnalysisRequest(
                character: makeCharacter(),
                existingSummary: nil,
                recentMessages: [],
                messagesToSummarize: [],
                existingMemories: []
            )
        )

        XCTAssertEqual(result.summary, "聊过远足。")
        XCTAssertEqual(result.memories.first?.kind, .preference)
        XCTAssertEqual(result.growthObservations, [
            ExtractedGrowthObservation(messageID: "p", signal: "promiseKept", quote: "你遵守了约定")
        ])
        XCTAssertEqual(result.forgetMemoryIDs, ["memory-old"])
    }

    func testAnalyzerRejectsMalformedOutputWithSafeError() async throws {
        let analyzer = OpenAICompatibleConversationInsightAnalyzer(
            chatClient: InsightChatClient(result: .success(["not-json"]))
        )

        do {
            _ = try await analyzer.analyze(
                configuration: makeMemoryChatConfiguration(),
                request: ConversationInsightAnalysisRequest(
                    character: makeCharacter(),
                    existingSummary: nil,
                    recentMessages: [],
                    messagesToSummarize: [],
                    existingMemories: []
                )
            )
            XCTFail("Expected malformed analysis to fail")
        } catch {
            XCTAssertEqual(error as? ModelServiceError, .decodingFailed)
        }
    }
}

@MainActor
final class ConversationInsightCoordinatorTests: XCTestCase {
    func testEditingBranchInvalidatesDerivedMemoriesWithoutRemovingEarlierOrExplicitEntries() async throws {
        let analyzer = StubInsightAnalyzer(result: .success(ConversationInsightResult(
            summary: "Old branch summary",
            memories: [
                ExtractedMemory(existingMemoryID: nil, kind: .event, title: "Old branch", detail: "Old plan", occurredAt: nil),
                ExtractedMemory(existingMemoryID: "saved", kind: .event, title: "Saved", detail: "Replacement", occurredAt: nil)
            ]
        )))
        let fixture = try makeCoordinatorFixture(analyzer: analyzer)
        defer { fixture.cleanup() }
        try seedCoordinatorFixture(fixture, messageCount: 5)
        let dependencies = fixture.dependencies
        let conversationID = "conversation-memory"
        let characterID = "character-memory"
        let earlier = makeMemory(id: "earlier", title: "Earlier", detail: "Earlier plan")
        let legacy = makeMemory(id: "legacy", title: "Legacy", detail: "Unknown message sources")
        var userEntry = makeMemory(id: "saved", title: "Saved", detail: "User-confirmed fact")
        userEntry.source = .userEntry
        var otherConversation = makeMemory(id: "unrelated", title: "Unrelated", detail: "Independent conversation")
        otherConversation.conversationID = "another-conversation"
        for memory in [legacy, userEntry, otherConversation] {
            try dependencies.memoryRepository.save(memory)
        }
        try dependencies.conversationInsightMutationRepository.apply(ConversationInsightMutation(
            memoriesToSave: [earlier], memoryIDsToDelete: [], digestToSave: nil,
            memoryProvenance: ConversationMemoryProvenance(messageIDs: ["message-0"], coveredUntil: nil)
        ))
        let changed = try await fixture.coordinator.process(conversationID: conversationID, characterID: characterID)
        XCTAssertTrue(changed)
        XCTAssertTrue(try dependencies.memoryRepository.fetchMemories(characterID: characterID)
            .contains { $0.title == "Old branch" })

        let conversations = dependencies.conversationRepository
        let deletion = dependencies.chatContentDeletionRepository
        var edited = try XCTUnwrap(conversations.fetchMessages(conversationID: conversationID).last)
        edited.text = "New plan"
        edited.updatedAt = .now
        let plan = try deletion.makePlan(scope: .branch(
            conversationID: conversationID, boundary: edited.createdAt, includesBoundary: false
        ))
        XCTAssertTrue(plan.messageIDs.isEmpty)
        try deletion.apply(plan, updating: edited)
        XCTAssertTrue(try conversations.fetchDigests(conversationID: conversationID).isEmpty)
        XCTAssertEqual(try conversations.fetchMessages(conversationID: conversationID).last?.text, edited.text)
        XCTAssertEqual(Set(try dependencies.memoryRepository.fetchMemories(characterID: characterID)),
                       [earlier, userEntry, otherConversation])

        let clear = try deletion.makePlan(scope: .allMessages(conversationID: conversationID))
        try deletion.apply(clear, updating: nil)
        XCTAssertEqual(Set(try dependencies.memoryRepository.fetchMemories(characterID: characterID)),
                       [userEntry, otherConversation])
    }

    func testV10MemoryMigrationKeepsEntriesAndPersistsProvenanceAcrossReopen() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = EverlyStorageLocation(applicationSupportURL: root)
        try FileManager.default.createDirectory(at: location.directory, withIntermediateDirectories: true)
        let legacy = makeMemory(id: "legacy", title: "V10", detail: "V10 derived fact")
        let modern = makeMemory(id: "modern", title: "V11", detail: "V11 derived fact")
        let message = makeMessage(id: "digest-input", text: "Digest input", role: .user, date: .now)
        do {
            let schema = Schema(versionedSchema: EverlySchemaV10.self)
            let configuration = ModelConfiguration("Everly", schema: schema, url: location.database, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [configuration])
            container.mainContext.insert(MemoryRecord(memory: legacy))
            container.mainContext.insert(MemoryMetadataRecord(
                memoryID: legacy.id, characterID: legacy.characterID, source: legacy.source,
                importance: legacy.importance, visibility: legacy.visibility, updatedAt: legacy.updatedAt
            ))
            container.mainContext.insert(MessageRecord(message: message))
            try container.mainContext.save()
        }
        do {
            let container = try EverlyModelContainerFactory.make(storage: location)
            let context = container.mainContext
            XCTAssertEqual(try SwiftDataMemoryRepository(context: context).fetchMemories(characterID: legacy.characterID), [legacy])
            let mutations = SwiftDataConversationInsightMutationRepository(context: context)
            try mutations.apply(ConversationInsightMutation(
                memoriesToSave: [modern], memoryIDsToDelete: [], digestToSave: nil,
                memoryProvenance: ConversationMemoryProvenance(messageIDs: [], coveredUntil: message.createdAt)
            ))
        }
        let container = try EverlyModelContainerFactory.make(storage: location)
        let context = container.mainContext
        let records = try context.fetch(FetchDescriptor<MemoryProvenanceRecord>())
        XCTAssertEqual(records.map(\.memoryID), [modern.id])
        XCTAssertEqual(records.first?.coveredUntil, message.createdAt)
        let deletion = SwiftDataChatContentDeletionRepository(context: context)
        let plan = try deletion.makePlan(scope: .message(conversationID: message.conversationID, messageID: message.id))
        try deletion.apply(plan, updating: nil)
        XCTAssertTrue(try context.fetch(FetchDescriptor<MemoryRecord>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<MemoryMetadataRecord>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<MemoryProvenanceRecord>()).isEmpty)
    }

    func testInFlightAnalysisCannotCommitAfterEditingSameMessageID() async throws {
        let analyzer = SuspendedInsightAnalyzer()
        let fixture = try makeCoordinatorFixture(analyzer: analyzer)
        defer { fixture.cleanup() }
        try seedCoordinatorFixture(fixture, messageCount: 5)
        let conversationID = "conversation-memory"
        let characterID = "character-memory"
        let conversations = fixture.dependencies.conversationRepository
        var edited = try XCTUnwrap(conversations.fetchMessages(conversationID: conversationID).last)
        edited.text = "Changed during analysis"
        let deletion = fixture.dependencies.chatContentDeletionRepository
        let plan = try deletion.makePlan(scope: .branch(
            conversationID: conversationID, boundary: edited.createdAt, includesBoundary: false
        ))
        let process = Task { try await fixture.coordinator.process(conversationID: conversationID, characterID: characterID) }
        await analyzer.waitUntilStarted()
        let edit = Result { try deletion.apply(plan, updating: edited) }
        await analyzer.resume()
        try edit.get()
        let changed = try await process.value
        XCTAssertFalse(changed)
        XCTAssertTrue(try conversations.fetchDigests(conversationID: conversationID).isEmpty)
        XCTAssertTrue(try fixture.dependencies.memoryRepository.fetchMemories(characterID: characterID).isEmpty)
        XCTAssertNil(try fixture.dependencies.memoryRepository.fetchRelationship(characterID: characterID))
    }

    func testGroupSummaryIgnoresLegacyDigestAndCannotChangePrivateMemoryOrRelationship() async throws {
        let privateMemory = makeMemory(id: "private", title: "Private fact", detail: "Private detail")
        let analyzer = StubInsightAnalyzer(result: .success(ConversationInsightResult(
            summary: "Group recap",
            memories: [ExtractedMemory(existingMemoryID: nil, kind: .event, title: "Extra", detail: "Extra", occurredAt: nil)],
            growthObservations: [growthObservation("message-0", .promiseKept, "内容 0")],
            forgetMemoryIDs: [privateMemory.id],
            proposedRelationshipKind: .lover
        )))
        let fixture = try makeCoordinatorFixture(analyzer: analyzer)
        defer { fixture.cleanup() }
        try seedCoordinatorFixture(fixture, messageCount: 5, groupMembers: ["character-memory", "other-member", "new-member"])
        let conversations = fixture.dependencies.conversationRepository
        var group = try XCTUnwrap(conversations.conversation(id: "conversation-memory"))
        group.participantIDs = ["character-memory", "other-member"]
        group.participantOrder = group.participantIDs
        try conversations.save(group)
        try conversations.save(makeMessage(
            id: "absent-member", text: "Only two were present", role: .user, date: Date(timeIntervalSince1970: 1_001.5)
        ))
        group.participantIDs.append("new-member")
        group.participantOrder = group.participantIDs
        try conversations.save(group)
        try fixture.dependencies.memoryRepository.save(privateMemory)
        try conversations.save(ConversationDigest(
            id: "legacy-mixed-summary", conversationID: group.id, text: "Old private content",
            coveredUntil: .distantFuture, createdAt: .now
        ))

        let denied = try await fixture.coordinator.process(conversationID: group.id, characterID: "outsider")
        XCTAssertFalse(denied)
        XCTAssertNil(analyzer.lastRequest)
        let summarized = try await fixture.coordinator.process(conversationID: group.id, characterID: "character-memory")
        XCTAssertTrue(summarized)

        let request = try XCTUnwrap(analyzer.lastRequest)
        XCTAssertTrue(request.isGroupSummary)
        XCTAssertNil(request.existingSummary)
        XCTAssertNil(request.confirmedRelationshipKind)
        XCTAssertTrue(request.existingMemories.isEmpty)
        XCTAssertEqual(request.messagesToSummarize.map(\.id), ["message-0", "message-1", "message-2"])
        let summaries = try conversations.fetchDigests(conversationID: group.id)
        let digestID = ConversationDigest.groupSummaryID(conversationID: group.id, participantIDs: Set(group.participantIDs))
        XCTAssertEqual(summaries.first { $0.id == digestID }?.text, "Group recap")
        XCTAssertEqual(try fixture.dependencies.memoryRepository.fetchMemories(characterID: "character-memory"), [privateMemory])
        XCTAssertNil(try fixture.dependencies.memoryRepository.fetchRelationship(characterID: "character-memory"))
        XCTAssertNil(try fixture.dependencies.confirmedRelationshipRepository.pendingProposal(characterID: "character-memory"))
    }

    func testMutationRepositoryAppliesDigestMemoryDeletionMemorySaveAndRelationshipTogether() throws {
        let fixture = try makeCoordinatorFixture(
            analyzer: StubInsightAnalyzer(result: .success(ConversationInsightResult()))
        )
        defer { fixture.cleanup() }
        try seedCoordinatorFixture(fixture, messageCount: 2)
        let deleted = makeMemory(id: "memory-delete", title: "旧记忆", detail: "即将删除")
        let inserted = makeMemory(id: "memory-insert", title: "新记忆", detail: "一次提交")
        try fixture.dependencies.memoryRepository.save(deleted)
        let coveredUntil = Date(timeIntervalSince1970: 2_000)

        try fixture.dependencies.conversationInsightMutationRepository.apply(
            ConversationInsightMutation(
                memoriesToSave: [inserted],
                memoryIDsToDelete: [deleted.id],
                digestToSave: ConversationDigest(
                    id: "digest-batch",
                    conversationID: "conversation-memory",
                    text: "批处理摘要",
                    coveredUntil: coveredUntil,
                    createdAt: coveredUntil
                ),
                growth: ConversationGrowthMutation(
                    conversationID: "conversation-memory",
                    state: try fixture.dependencies.confirmedRelationshipRepository.state(characterID: "character-memory"),
                    observations: [growthObservation("message-0", .promiseKept, "内容 0")]
                )
            )
        )

        XCTAssertEqual(
            try fixture.dependencies.memoryRepository.fetchMemories(characterID: "character-memory"),
            [inserted]
        )
        XCTAssertEqual(
            try fixture.dependencies.confirmedRelationshipRepository.growthStage(characterID: "character-memory"),
            .buildingConnection
        )
        XCTAssertEqual(
            try fixture.dependencies.conversationRepository.fetchDigests(
                conversationID: "conversation-memory"
            ).map(\.text),
            ["批处理摘要"]
        )
    }

    func testCoordinatorSummarizesDeduplicatesForgetsAndUpdatesRelationship() async throws {
        let analyzer = StubInsightAnalyzer(result: .success(ConversationInsightResult(
            summary: "更新后的会话摘要",
            memories: [
                ExtractedMemory(
                    existingMemoryID: nil,
                    kind: .preference,
                    title: " 喜欢茶 ",
                    detail: "用户现在更喜欢乌龙茶",
                    occurredAt: nil
                ),
                ExtractedMemory(
                    existingMemoryID: nil,
                    kind: .event,
                    title: "周末远足",
                    detail: "约定周末一起远足",
                    occurredAt: "2026-09-01T00:00:00Z"
                )
            ],
            growthObservations: [growthObservation("message-4", .promiseKept, "你兑现了约定")],
            forgetMemoryIDs: ["memory-forgotten", "unknown"]
        )))
        let fixture = try makeCoordinatorFixture(analyzer: analyzer)
        defer { fixture.cleanup() }
        try seedCoordinatorFixture(fixture, messageCount: 5)
        let conversations = fixture.dependencies.conversationRepository
        var source = try XCTUnwrap(conversations.fetchMessages(conversationID: "conversation-memory").last)
        source.text = "你兑现了约定，我们一起完成了徒步。"
        try conversations.save(source)
        try fixture.dependencies.memoryRepository.save(makeMemory(
            id: "memory-tea",
            title: "喜欢茶",
            detail: "用户喜欢绿茶"
        ))
        try fixture.dependencies.memoryRepository.save(makeMemory(
            id: "memory-forgotten",
            title: "旧住址",
            detail: "一条需要忘记的信息"
        ))
        try fixture.dependencies.memoryRepository.save(EverlyRelationship(
            id: "relationship",
            characterID: "character-memory",
            stage: .friend,
            closeness: 30,
            updatedAt: .now
        ))

        let changed = try await fixture.coordinator.process(
            conversationID: "conversation-memory",
            characterID: "character-memory"
        )

        XCTAssertTrue(changed)
        let request = try XCTUnwrap(analyzer.lastRequest)
        XCTAssertEqual(request.messagesToSummarize.count, 3)
        XCTAssertEqual(request.recentMessages.count, 4)
        let digests = try fixture.dependencies.conversationRepository.fetchDigests(
            conversationID: "conversation-memory"
        )
        XCTAssertEqual(digests.first?.text, "更新后的会话摘要")
        XCTAssertEqual(digests.first?.coveredUntil, request.messagesToSummarize.last?.createdAt)

        let memories = try fixture.dependencies.memoryRepository.fetchMemories(
            characterID: "character-memory"
        )
        XCTAssertEqual(memories.count, 2)
        XCTAssertEqual(memories.first(where: { $0.id == "memory-tea" })?.detail, "用户现在更喜欢乌龙茶")
        XCTAssertNil(memories.first(where: { $0.id == "memory-forgotten" }))
        XCTAssertTrue(memories.contains { $0.title == "周末远足" })
        let relationship = try fixture.dependencies.memoryRepository.fetchRelationship(
            characterID: "character-memory"
        )
        XCTAssertEqual(relationship?.stage, .friend)
        XCTAssertEqual(relationship?.closeness, 30)
        let relationships = fixture.dependencies.confirmedRelationshipRepository
        XCTAssertEqual(try relationships.growthStage(characterID: "character-memory"), .buildingConnection)
        XCTAssertNil(try relationships.state(characterID: "character-memory").kind)

    }

    func testGrowthRejectsForeignEvidenceAndDeduplicatesSource() async throws {
        let fixture = try makeCoordinatorFixture(analyzer: StubInsightAnalyzer(result: .success(ConversationInsightResult(
            growthObservations: [
                growthObservation("foreign", .promiseKept, "真实承诺"),
                growthObservation("message-1", .sharedMilestone, "内容 1"),
                growthObservation("message-0", .sharedMilestone, "虚构证据")
            ]
        ))))
        defer { fixture.cleanup() }
        try seedCoordinatorFixture(fixture, messageCount: 2)
        let id = "character-memory"
        let conversationID = "conversation-memory"
        let dependencies = fixture.dependencies
        let noGrowth = try await fixture.coordinator.process(conversationID: conversationID, characterID: id)
        XCTAssertFalse(noGrowth)

        let relationships = dependencies.confirmedRelationshipRepository
        let mutation = try ConversationInsightMutation(
            memoriesToSave: [], memoryIDsToDelete: [], digestToSave: nil,
            growth: ConversationGrowthMutation(
                conversationID: conversationID, state: relationships.state(characterID: id),
                observations: [
                    growthObservation("message-0", .sharedMilestone, "内容 0"),
                    growthObservation("message-0", .promiseKept, "内容 0")
                ]
            )
        )
        XCTAssertTrue(try dependencies.conversationInsightMutationRepository.apply(mutation))
        XCTAssertFalse(try dependencies.conversationInsightMutationRepository.apply(mutation))
        let experiences = try relationships.sharedExperiences(characterID: id)
        XCTAssertEqual(experiences.map(\.id), ["message-0"])
        XCTAssertEqual(experiences.first?.excerpt, "内容 0")
        XCTAssertEqual(try relationships.growthStage(characterID: id), .buildingConnection)
        XCTAssertNil(try relationships.state(characterID: id).kind)

        let conversations = dependencies.conversationRepository
        var edited = try XCTUnwrap(conversations.fetchMessages(conversationID: conversationID).first)
        edited.text = "编辑后的正文"
        let deletion = dependencies.chatContentDeletionRepository
        let plan = try deletion.makePlan(scope: .branch(
            conversationID: conversationID, boundary: edited.createdAt, includesBoundary: false
        ))
        try deletion.apply(plan, updating: edited)
        XCTAssertTrue(try relationships.sharedExperiences(characterID: id).isEmpty)
        XCTAssertEqual(try relationships.growthStage(characterID: id), .gettingToKnow)
        XCTAssertFalse(try dependencies.conversationInsightMutationRepository.apply(mutation))
    }

    func testGrowthStagesFollowPromisesUnderstandingAndSharedExperiences() throws {
        let fixture = try makeCoordinatorFixture(analyzer: StubInsightAnalyzer(result: .success(ConversationInsightResult())))
        defer { fixture.cleanup() }
        try seedCoordinatorFixture(fixture, messageCount: 7)
        let relationships = fixture.dependencies.confirmedRelationshipRepository
        let id = "character-memory"
        let state = try relationships.state(characterID: id)
        func record(_ observations: [ExtractedGrowthObservation]) throws {
            XCTAssertTrue(try fixture.dependencies.conversationInsightMutationRepository.apply(
                ConversationInsightMutation(
                    memoriesToSave: [], memoryIDsToDelete: [], digestToSave: nil,
                    growth: ConversationGrowthMutation(
                        conversationID: "conversation-memory", state: state, observations: observations
                    )
                )
            ))
        }
        try record([
            growthObservation("message-0", .promiseKept, "内容 0"),
            growthObservation("message-2", .understandingReached, "内容 2"),
            growthObservation("message-4", .sharedMilestone, "内容 4")
        ])
        XCTAssertEqual(try relationships.growthStage(characterID: id), .establishedConnection)
        try record([growthObservation("message-6", .promiseBroken, "内容 6")])
        XCTAssertEqual(try relationships.growthStage(characterID: id), .buildingConnection)
        XCTAssertNil(try relationships.firstConfirmationDate(characterID: id))

        let first = UUID()
        let date = Date.now
        try relationships.apply(.propose(id: first, kind: .confidant, by: .character), characterID: id, at: date)
        XCTAssertNil(try relationships.firstConfirmationDate(characterID: id))
        let confirmedAt = date.addingTimeInterval(1)
        try relationships.apply(.respond(proposalID: first, accept: true, by: .user), characterID: id, at: confirmedAt)
        let second = UUID()
        try relationships.apply(.propose(id: second, kind: .partner, by: .user), characterID: id, at: date.addingTimeInterval(2))
        try relationships.apply(.respond(proposalID: second, accept: true, by: .character), characterID: id, at: date.addingTimeInterval(3))
        XCTAssertEqual(try relationships.firstConfirmationDate(characterID: id), confirmedAt)
        XCTAssertEqual(try relationships.growthStage(characterID: id), .buildingConnection)
        let dependencies = fixture.dependencies
        let keepsakes = KeepsakesFeatureViewModel(
            chat: dependencies.chatKeepsakeRepository,
            characters: dependencies.characterRepository,
            relationships: relationships,
            presentMessages: { messages in
                messages.map { message in
                    ChatMessage(
                        id: message.id, senderID: message.senderID, senderName: message.senderName,
                        text: message.text, time: "", createdAt: message.createdAt,
                        isCurrentUser: message.role == .user, deliveryState: .sent
                    )
                }
            }
        )
        let experience = try XCTUnwrap(relationships.sharedExperiences(characterID: id).first)
        keepsakes.load()
        let events = keepsakes.timeline(moments: []).filter { $0.matches(.events) }
        XCTAssertEqual(events.map(\.id), ["anniversary:\(id)", "chat:\(experience.id)"])
        XCTAssertEqual(events.first?.date, confirmedAt)
        XCTAssertFalse(events.contains { $0.matches(.photos) })

        try dependencies.chatKeepsakeRepository.save(experience.source)
        keepsakes.load()
        let combined = keepsakes.timeline(moments: [])
        XCTAssertEqual(combined.count, 2)
        XCTAssertEqual(combined.filter { $0.matches(.events) }.count, 2)
        XCTAssertEqual(combined.filter { $0.matches(.messages) }.map(\.id), ["chat:\(experience.id)"])
        try dependencies.chatKeepsakeRepository.remove(experience.source)
        keepsakes.load()
        XCTAssertEqual(keepsakes.timeline(moments: []).map(\.id), events.map(\.id))
    }

    func testPausedAndResumedGrowthRejectsEarlierSources() async throws {
        let analyzer = StubInsightAnalyzer(result: .success(ConversationInsightResult(
            growthObservations: [growthObservation("message-0", .promiseKept, "内容 0")]
        )))
        let fixture = try makeCoordinatorFixture(analyzer: analyzer)
        defer { fixture.cleanup() }
        try seedCoordinatorFixture(fixture, messageCount: 2)
        let characterID = "character-memory"
        let conversationID = "conversation-memory"
        let relationships = fixture.dependencies.confirmedRelationshipRepository
        try relationships.apply(.userControl(.pause), characterID: characterID, at: .now)
        let paused = try await fixture.coordinator.process(conversationID: conversationID, characterID: characterID)
        XCTAssertFalse(paused)
        XCTAssertFalse(try XCTUnwrap(analyzer.lastRequest).allowsRelationshipGrowth)
        try relationships.apply(.userControl(.resume), characterID: characterID, at: .now)
        let resumed = try await fixture.coordinator.process(conversationID: conversationID, characterID: characterID)
        XCTAssertFalse(resumed)
        XCTAssertTrue(try XCTUnwrap(analyzer.lastRequest).allowsRelationshipGrowth)
        try relationships.apply(.userControl(.end), characterID: characterID, at: .now)
        let ended = try await fixture.coordinator.process(conversationID: conversationID, characterID: characterID)
        XCTAssertFalse(ended)
        XCTAssertEqual(try relationships.growthStage(characterID: characterID), .gettingToKnow)
    }

    func testV14DiskMigrationKeepsLegacyRecordsAndReopensGrowth() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) } // Temporary test store only.
        let storage = EverlyStorageLocation(applicationSupportURL: root)
        try FileManager.default.createDirectory(at: storage.directory, withIntermediateDirectories: true)
        let character = makeCharacter()
        let source = makeMessage(id: "shared", text: "一起完成约定的徒步", role: .user, date: .now)
        let legacyRelationship = EverlyRelationship(
            id: "legacy-growth", characterID: character.id, stage: .bestFriend, closeness: 99, updatedAt: .now
        )
        do {
            let schema = Schema(versionedSchema: EverlySchemaV14.self)
            let config = ModelConfiguration("Everly", schema: schema, url: storage.database, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [config])
            let context = container.mainContext
            context.insert(CharacterRecord(character: character))
            context.insert(ConversationRecord(conversation: EverlyConversation(
                id: source.conversationID, title: character.name, kind: .direct,
                participantIDs: [character.id], participantOrder: [character.id], groupReplyMode: .automatic,
                selectedResponderID: nil, generatesVoiceReplies: false, isPinned: false, lastReadAt: nil,
                createdAt: source.createdAt, updatedAt: source.updatedAt
            )))
            context.insert(MessageRecord(message: source))
            context.insert(RelationshipRecord(relationship: legacyRelationship))
            try context.save()
        }
        do {
            let container = try EverlyModelContainerFactory.make(storage: storage)
            let context = container.mainContext
            let relationships = SwiftDataConfirmedRelationshipRepository(context: context)
            XCTAssertEqual(try relationships.growthStage(characterID: character.id), .gettingToKnow)
            XCTAssertEqual(
                try SwiftDataMemoryRepository(context: context).fetchRelationship(characterID: character.id),
                legacyRelationship
            )
            XCTAssertTrue(try SwiftDataConversationInsightMutationRepository(context: context).apply(
                ConversationInsightMutation(
                    memoriesToSave: [], memoryIDsToDelete: [], digestToSave: nil,
                    growth: ConversationGrowthMutation(
                        conversationID: source.conversationID, state: relationships.state(characterID: character.id),
                        observations: [growthObservation(source.id, .sharedMilestone, source.text)]
                    )
                )
            ))
        }
        let container = try EverlyModelContainerFactory.make(storage: storage)
        let relationships = SwiftDataConfirmedRelationshipRepository(context: container.mainContext)
        XCTAssertEqual(try relationships.sharedExperiences(characterID: character.id).map(\.id), [source.id])
        XCTAssertEqual(try relationships.growthStage(characterID: character.id), .buildingConnection)
    }

    func testCoordinatorFailureDoesNotMutateExistingData() async throws {
        let analyzer = StubInsightAnalyzer(result: .failure(ModelServiceError.decodingFailed))
        let fixture = try makeCoordinatorFixture(analyzer: analyzer)
        defer { fixture.cleanup() }
        try seedCoordinatorFixture(fixture, messageCount: 2)
        let memory = makeMemory(id: "memory-stable", title: "稳定记忆", detail: "保持不变")
        try fixture.dependencies.memoryRepository.save(memory)

        do {
            _ = try await fixture.coordinator.process(
                conversationID: "conversation-memory",
                characterID: "character-memory"
            )
            XCTFail("Expected analyzer failure")
        } catch {
            XCTAssertEqual(error as? ModelServiceError, .decodingFailed)
        }

        XCTAssertEqual(
            try fixture.dependencies.memoryRepository.fetchMemories(characterID: "character-memory"),
            [memory]
        )
        XCTAssertEqual(
            try fixture.dependencies.conversationRepository.fetchDigests(
                conversationID: "conversation-memory"
            ),
            []
        )
        XCTAssertNil(
            try fixture.dependencies.memoryRepository.fetchRelationship(characterID: "character-memory")
        )
    }

    func testRelationshipGroupCreateAndEditPersistAcrossViewModelReconstruction() throws {
        let fixture = try makeCoordinatorFixture(
            analyzer: StubInsightAnalyzer(result: .success(ConversationInsightResult()))
        )
        defer { fixture.cleanup() }
        var firstCharacter = makeCharacter()
        firstCharacter.id = "character-first"
        firstCharacter.name = "林舟"
        var secondCharacter = makeCharacter()
        secondCharacter.id = "character-second"
        secondCharacter.name = "顾言"
        secondCharacter.createdAt = firstCharacter.createdAt.addingTimeInterval(1)
        secondCharacter.updatedAt = secondCharacter.createdAt
        try fixture.dependencies.characterRepository.save(firstCharacter)
        try fixture.dependencies.characterRepository.save(secondCharacter)
        let firstViewModel = makeRelationshipsViewModel(fixture)
        firstViewModel.load()

        let created = try firstViewModel.saveGroup(
            title: " 常联系 ",
            characterIDs: [firstCharacter.id]
        )
        let reconstructedForEdit = makeRelationshipsViewModel(fixture)
        reconstructedForEdit.load()

        XCTAssertEqual(reconstructedForEdit.groups.first?.title, "常联系")
        XCTAssertEqual(reconstructedForEdit.groups.first?.characterIDs, [firstCharacter.id])
        let edited = try reconstructedForEdit.saveGroup(
            id: created.id,
            title: "知心朋友",
            characterIDs: [firstCharacter.id, secondCharacter.id]
        )
        let reconstructedForRead = makeRelationshipsViewModel(fixture)
        reconstructedForRead.load()

        XCTAssertEqual(reconstructedForRead.groups.map(\.id), [created.id])
        XCTAssertEqual(reconstructedForRead.groups.first?.title, "知心朋友")
        XCTAssertEqual(Set(reconstructedForRead.groups.first?.characterIDs ?? []), [firstCharacter.id, secondCharacter.id])
        XCTAssertEqual(edited.createdAt, created.createdAt)
        XCTAssertGreaterThanOrEqual(edited.updatedAt, created.updatedAt)
    }

    func testRelationshipGroupRejectsEmptyTitleAndNormalizesUnknownCharacterIDs() throws {
        let fixture = try makeCoordinatorFixture(
            analyzer: StubInsightAnalyzer(result: .success(ConversationInsightResult()))
        )
        defer { fixture.cleanup() }
        let character = makeCharacter()
        try fixture.dependencies.characterRepository.save(character)
        let viewModel = makeRelationshipsViewModel(fixture)
        viewModel.load()

        XCTAssertThrowsError(
            try viewModel.saveGroup(title: "  \n ", characterIDs: [character.id])
        ) { error in
            guard case .invalidInput = error as? EverlyError else {
                return XCTFail("Expected invalid input")
            }
        }
        let saved = try viewModel.saveGroup(
            title: "有效分组",
            characterIDs: [character.id, "unknown-character"]
        )

        XCTAssertEqual(saved.characterIDs, [character.id])
        XCTAssertEqual(try fixture.dependencies.memoryRepository.fetchGroups().first?.characterIDs, [character.id])
    }

    func testDeletingRelationshipGroupLeavesCharactersIntact() throws {
        let fixture = try makeCoordinatorFixture(
            analyzer: StubInsightAnalyzer(result: .success(ConversationInsightResult()))
        )
        defer { fixture.cleanup() }
        let character = makeCharacter()
        try fixture.dependencies.characterRepository.save(character)
        let viewModel = makeRelationshipsViewModel(fixture)
        viewModel.load()
        let group = try viewModel.saveGroup(title: "稍后整理", characterIDs: [character.id])

        try viewModel.deleteGroup(id: group.id)

        XCTAssertTrue(viewModel.groups.isEmpty)
        XCTAssertTrue(try fixture.dependencies.memoryRepository.fetchGroups().isEmpty)
        XCTAssertEqual(try fixture.dependencies.characterRepository.character(id: character.id), character)
    }

    func testRelationshipSearchStageAndGroupFiltersUseCurrentPersistedData() throws {
        let fixture = try makeCoordinatorFixture(
            analyzer: StubInsightAnalyzer(result: .success(ConversationInsightResult()))
        )
        defer { fixture.cleanup() }
        var closeCharacter = makeCharacter()
        closeCharacter.id = "character-close"
        closeCharacter.name = "林舟"
        closeCharacter.status = "正在读书"
        var friendCharacter = makeCharacter()
        friendCharacter.id = "character-friend"
        friendCharacter.name = "顾言"
        friendCharacter.status = "准备散步"
        // Formal-relationship commands guard against commands older than the state's
        // updatedAt, which derives from createdAt; both characters stay in the past.
        friendCharacter.createdAt = closeCharacter.createdAt.addingTimeInterval(-1)
        friendCharacter.updatedAt = friendCharacter.createdAt
        try fixture.dependencies.characterRepository.save(closeCharacter)
        try fixture.dependencies.characterRepository.save(friendCharacter)
        try fixture.dependencies.memoryRepository.save(EverlyRelationship(
            id: "relationship-close",
            characterID: closeCharacter.id,
            stage: .close,
            closeness: 75,
            updatedAt: .now
        ))
        try fixture.dependencies.memoryRepository.save(EverlyRelationship(
            id: "relationship-friend",
            characterID: friendCharacter.id,
            stage: .friend,
            closeness: 40,
            updatedAt: .now
        ))
        let repository = fixture.dependencies.confirmedRelationshipRepository
        for (id, kind) in [(closeCharacter.id, RelationshipKind.confidant), (friendCharacter.id, RelationshipKind.friend)] {
            let proposalID = UUID()
            try repository.apply(.propose(id: proposalID, kind: kind, by: .user), characterID: id, at: .now)
            try repository.apply(.respond(proposalID: proposalID, accept: true, by: .character), characterID: id, at: .now)
        }
        let viewModel = makeRelationshipsViewModel(fixture)
        viewModel.load()
        let group = try viewModel.saveGroup(title: "阅读伙伴", characterIDs: [closeCharacter.id])

        XCTAssertEqual(
            viewModel.filteredPeople(searchText: "散步", relationshipFilter: .all, groupID: nil).map(\.id),
            [friendCharacter.id]
        )
        XCTAssertEqual(
            viewModel.filteredPeople(searchText: "", relationshipFilter: .close, groupID: nil).map(\.id),
            [closeCharacter.id]
        )
        XCTAssertEqual(
            viewModel.filteredPeople(searchText: "", relationshipFilter: .friends, groupID: nil).map(\.id),
            [friendCharacter.id]
        )
        XCTAssertEqual(
            viewModel.filteredPeople(searchText: "", relationshipFilter: .all, groupID: group.id).map(\.id),
            [closeCharacter.id]
        )

        _ = try viewModel.saveGroup(
            id: group.id,
            title: group.title,
            characterIDs: [friendCharacter.id]
        )
        XCTAssertEqual(
            viewModel.filteredPeople(searchText: "", relationshipFilter: .all, groupID: group.id).map(\.id),
            [friendCharacter.id]
        )
    }

    private func makeRelationshipsViewModel(_ fixture: CoordinatorFixture) -> RelationshipsFeatureViewModel {
        RelationshipsFeatureViewModel(
            characterRepository: fixture.dependencies.characterRepository,
            memoryRepository: fixture.dependencies.memoryRepository,
            confirmedRelationships: fixture.dependencies.confirmedRelationshipRepository
        )
    }

    private func makeCoordinatorFixture(analyzer: any ConversationInsightAnalyzing) throws -> CoordinatorFixture {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyMemoryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let dependencies = try AppDependencies.inMemory(
            applicationSupportURL: rootURL,
            conversationInsightAnalyzer: analyzer
        )
        let coordinator = ConversationInsightCoordinator(
            conversationRepository: dependencies.conversationRepository,
            characterRepository: dependencies.characterRepository,
            memoryRepository: dependencies.memoryRepository,
            mutationRepository: dependencies.conversationInsightMutationRepository,
            modelConfigurationRepository: dependencies.modelConfigurationRepository,
            confirmedRelationships: dependencies.confirmedRelationshipRepository,
            analyzer: analyzer,
            policy: ConversationMaintenancePolicy(
                summaryTriggerMessageCount: 4,
                retainedRecentMessageCount: 2,
                analysisMessageCount: 4
            )
        )
        return CoordinatorFixture(dependencies: dependencies, coordinator: coordinator, rootURL: rootURL)
    }

    private func seedCoordinatorFixture(
        _ fixture: CoordinatorFixture, messageCount: Int, groupMembers: [String]? = nil
    ) throws {
        try fixture.dependencies.characterRepository.save(makeCharacter())
        let now = Date(timeIntervalSince1970: 1_000)
        try fixture.dependencies.conversationRepository.save(EverlyConversation(
            id: "conversation-memory",
            title: "记忆会话",
            kind: groupMembers == nil ? .direct : .group,
            participantIDs: groupMembers ?? ["character-memory"],
            participantOrder: groupMembers ?? ["character-memory"],
            groupReplyMode: .automatic,
            selectedResponderID: "character-memory",
            generatesVoiceReplies: false,
            isPinned: false,
            lastReadAt: now,
            createdAt: now,
            updatedAt: now
        ))
        for index in 0..<messageCount {
            try fixture.dependencies.conversationRepository.save(makeMessage(
                id: "message-\(index)",
                text: "内容 \(index)",
                role: index.isMultiple(of: 2) ? .user : .assistant,
                date: now.addingTimeInterval(TimeInterval(index))
            ))
        }
        try fixture.dependencies.modelConfigurationRepository.save(makeMemoryChatConfiguration())
    }
}

private actor SuspendedInsightAnalyzer: ConversationInsightAnalyzing {
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?

    func analyze(
        configuration: ModelServiceConfiguration, request: ConversationInsightAnalysisRequest
    ) async throws -> ConversationInsightResult {
        await withCheckedContinuation { continuation in
            release = continuation
            startWaiter?.resume()
            startWaiter = nil
        }
        return ConversationInsightResult(
            summary: "Stale summary",
            memories: [ExtractedMemory(existingMemoryID: nil, kind: .event, title: "Stale", detail: "Stale", occurredAt: nil)],
            growthObservations: [growthObservation("message-4", .promiseKept, "内容 4")]
        )
    }

    func waitUntilStarted() async {
        if release == nil {
            await withCheckedContinuation { startWaiter = $0 }
        }
    }

    func resume() {
        release?.resume()
        release = nil
    }
}

private final class InsightChatClient: ChatCompletionStreaming, @unchecked Sendable {
    let result: Result<[String], Error>
    private let lock = NSLock()
    private var storedMessages: [ChatCompletionMessage] = []

    var lastMessages: [ChatCompletionMessage] { lock.withLock { storedMessages } }

    init(result: Result<[String], Error>) {
        self.result = result
    }

    func streamCompletion(
        configuration: ModelServiceConfiguration,
        messages: [ChatCompletionMessage]
    ) -> AsyncThrowingStream<String, Error> {
        lock.withLock { storedMessages = messages }
        return AsyncThrowingStream<String, Error> { continuation in
            switch result {
            case .success(let deltas):
                for delta in deltas {
                    continuation.yield(delta)
                }
                continuation.finish()
            case .failure(let error):
                continuation.finish(throwing: error)
            }
        }
    }
}

private final class StubInsightAnalyzer: ConversationInsightAnalyzing, @unchecked Sendable {
    private let lock = NSLock()
    private let result: Result<ConversationInsightResult, Error>
    private var storedLastRequest: ConversationInsightAnalysisRequest?

    init(result: Result<ConversationInsightResult, Error>) {
        self.result = result
    }

    var lastRequest: ConversationInsightAnalysisRequest? {
        lock.lock()
        defer { lock.unlock() }
        return storedLastRequest
    }

    func analyze(
        configuration: ModelServiceConfiguration,
        request: ConversationInsightAnalysisRequest
    ) async throws -> ConversationInsightResult {
        lock.withLock { storedLastRequest = request }
        return try result.get()
    }
}

private struct CoordinatorFixture {
    let dependencies: AppDependencies
    let coordinator: ConversationInsightCoordinator
    let rootURL: URL

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

private func makeCharacter() -> EverlyCharacter {
    EverlyCharacter(
        id: "character-memory",
        name: "记忆角色",
        avatarPath: nil,
        status: "温和",
        persona: "认真记住共同经历",
        scenario: "日常陪伴",
        firstMessage: "你好",
        exampleDialogue: "",
        systemPrompt: "",
        lorebookJSON: nil,
        alternateGreetings: [],
        extensionsJSON: nil,
        avatarStyle: AvatarStyle.blue.rawValue,
        isArchived: false,
        chatModelOverride: nil,
        ttsVoice: nil,
        proactiveMessagesEnabled: false,
        proactiveMinimumHours: 8,
        proactiveMaximumHours: 24,
        nextProactiveMessageAt: nil,
        momentsEnabled: true,
        momentMinimumHours: 8,
        momentMaximumHours: 24,
        nextMomentAt: nil,
        createdAt: .now,
        updatedAt: .now,
        identity: CharacterIdentity(age: 28)
    )
}

private func makeMessage(
    id: String,
    text: String,
    role: ChatRole,
    status: MessageStatus = .sent,
    date: Date
) -> EverlyMessage {
    EverlyMessage(
        id: id,
        conversationID: "conversation-memory",
        senderID: role == .user ? EverlyUserProfile.currentUserID : "character-memory",
        senderName: role == .user ? "用户" : "记忆角色",
        role: role,
        text: text,
        status: status,
        errorCode: status == .failed ? "test_failure" : nil,
        attachmentIDs: [],
        replacesMessageID: nil,
        createdAt: date,
        updatedAt: date
    )
}

private func makeMemory(id: String, title: String, detail: String) -> EverlyMemory {
    EverlyMemory(
        id: id,
        characterID: "character-memory",
        conversationID: "conversation-memory",
        kind: .preference,
        title: title,
        detail: detail,
        occurredAt: nil,
        createdAt: Date(timeIntervalSince1970: 500),
        updatedAt: Date(timeIntervalSince1970: 500)
    )
}

private func makeMemoryChatConfiguration() -> ModelServiceConfiguration {
    ModelServiceConfiguration(
        capability: .chat,
        baseURL: "https://example.com/v1",
        apiKey: "",
        modelName: "memory-model",
        isEnabled: true,
        followsChatConfiguration: false,
        updatedAt: .now
    )
}


private func growthObservation(
    _ messageID: String, _ signal: RelationshipGrowthSignal, _ quote: String
) -> ExtractedGrowthObservation {
    ExtractedGrowthObservation(messageID: messageID, signal: signal.rawValue, quote: quote)
}
