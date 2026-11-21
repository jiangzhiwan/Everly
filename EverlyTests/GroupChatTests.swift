import Foundation
import XCTest
@testable import Everly

final class GroupChatServiceTests: XCTestCase {
    func testAutomaticSelectorPrioritizesNamedCharactersAndLimitsGroupAddressToThree() {
        let characters = [
            makeGroupCharacter(id: "one", name: "阿蓝", persona: "喜欢音乐"),
            makeGroupCharacter(id: "two", name: "阿橙", persona: "喜欢电影"),
            makeGroupCharacter(id: "three", name: "阿绿", persona: "喜欢旅行"),
            makeGroupCharacter(id: "four", name: "阿紫", persona: "喜欢阅读")
        ]
        let conversation = makeGroupConversation(
            participantIDs: characters.map(\.id),
            mode: .automatic
        )
        let selector = GroupResponderSelector()

        let named = selector.responders(
            conversation: conversation,
            participants: characters,
            recentMessages: [makeGroupMessage(
                id: "named",
                conversationID: conversation.id,
                senderID: EverlyUserProfile.currentUserID,
                senderName: "用户",
                role: .user,
                text: "阿橙和阿蓝，你们怎么看？"
            )]
        )
        let wholeGroup = selector.responders(
            conversation: conversation,
            participants: characters,
            recentMessages: [makeGroupMessage(
                id: "all",
                conversationID: conversation.id,
                senderID: EverlyUserProfile.currentUserID,
                senderName: "用户",
                role: .user,
                text: "大家周末想做什么？"
            )]
        )
        let unaddressed = selector.responders(
            conversation: conversation,
            participants: characters,
            recentMessages: [makeGroupMessage(
                id: "generic",
                conversationID: conversation.id,
                senderID: EverlyUserProfile.currentUserID,
                senderName: "用户",
                role: .user,
                text: "今天过得怎么样？"
            )]
        )

        XCTAssertEqual(named.map(\.id), ["one", "two"])
        XCTAssertEqual(wholeGroup.map(\.id), ["one", "two", "three"])
        XCTAssertEqual(unaddressed.count, 1)
    }

    func testGroupPromptAttributesSpeakersAndPreventsSpeakingForOthers() throws {
        let current = makeGroupCharacter(id: "one", name: "阿蓝", persona: "认真倾听")
        let other = makeGroupCharacter(id: "two", name: "阿橙", persona: "直接表达")
        let prompt = GroupChatPromptBuilder().messages(context: GroupChatContext(
            conversationID: "group",
            character: current,
            participants: [current, other],
            conversationMessages: [
                makeGroupMessage(
                    id: "user",
                    conversationID: "group",
                    senderID: EverlyUserProfile.currentUserID,
                    senderName: "用户",
                    role: .user,
                    text: "你们好"
                ),
                makeGroupMessage(
                    id: "other",
                    conversationID: "group",
                    senderID: other.id,
                    senderName: other.name,
                    role: .assistant,
                    text: "你好"
                ),
                makeGroupMessage(
                    id: "private",
                    conversationID: "direct",
                    senderID: current.id,
                    senderName: current.name,
                    role: .assistant,
                    text: "仅限私聊"
                )
            ],
            summary: ConversationDigest(
                id: "legacy-mixed-summary", conversationID: "group", text: "旧摘要中的私聊内容",
                coveredUntil: .distantFuture, createdAt: .now
            ),
            userProfile: EverlyUserProfile(
                id: EverlyUserProfile.currentUserID,
                nickname: "小满",
                preferredAddress: "满满",
                relationshipPace: UserRelationshipPace.gradual.rawValue,
                interests: "徒步",
                avatarPath: nil,
                updatedAt: .now
            ),
            lifeDataSummary: nil
        ))

        let system = try XCTUnwrap(prompt.first)
        XCTAssertEqual(system.role, .system)
        XCTAssertTrue(system.content.contains("Reply only as 阿蓝"))
        XCTAssertTrue(system.content.contains("never write dialogue or actions for another participant"))
        XCTAssertTrue(system.content.contains("User name: 小满"))
        XCTAssertTrue(system.content.contains("User preferred address: 满满"))
        XCTAssertTrue(system.content.contains("User conversation pace: gradual"))
        XCTAssertTrue(system.content.contains("User interests: 徒步"))
        XCTAssertFalse(system.content.contains("旧摘要中的私聊内容"))
        XCTAssertEqual(prompt.dropFirst().map(\.role), [.user, .user])
        XCTAssertEqual(prompt.dropFirst().map(\.content), ["[用户]: 你们好", "[阿橙]: 你好"])
    }

    func testGroupPromptUsesOnlyVerifiedSummaryFromCurrentGroup() throws {
        let character = makeGroupCharacter(id: "one", name: "阿蓝", persona: "认真倾听")
        let conversationID = "group"
        let old = makeGroupMessage(
            id: "old", conversationID: conversationID, senderID: character.id,
            senderName: character.name, role: .assistant, text: "已纳入摘要"
        )
        var latest = old
        latest.id = "latest"
        latest.text = "最新对话"
        latest.createdAt = old.createdAt.addingTimeInterval(1)
        let digest = ConversationDigest(
            id: ConversationDigest.groupSummaryID(conversationID: conversationID, participantIDs: [character.id]),
            conversationID: conversationID, text: "群聊摘要", coveredUntil: old.createdAt, createdAt: .now
        )
        let prompt = GroupChatPromptBuilder().messages(context: GroupChatContext(
            conversationID: conversationID, character: character, participants: [character],
            conversationMessages: [old, latest], summary: digest, userProfile: .empty, lifeDataSummary: nil
        ))

        XCTAssertTrue(try XCTUnwrap(prompt.first?.content).contains("群聊摘要"))
        XCTAssertEqual(prompt.dropFirst().map(\.content), ["[阿蓝]: 最新对话"])
    }
}

@MainActor
final class GroupChatViewModelTests: XCTestCase {
    func testNewMemberDoesNotReceiveEarlierHistoryEvenThroughAnExistingMember() async throws {
        let fixture = try makeGroupFixture(steps: [.success("当前回复")])
        defer { fixture.cleanup() }
        let repository = fixture.dependencies.conversationRepository
        let groupID = try prepareGroup(fixture: fixture)
        try selectGroupMembers(["one", "two"], groupID: groupID, fixture: fixture)
        let previous = makeGroupMessage(
            id: "previous", conversationID: groupID, senderID: currentUser.id,
            senderName: currentUser.name, role: .user, text: "早期成员的文字"
        )
        try repository.save(previous)
        try repository.save(ConversationDigest(
            id: "group-summary-v1:\(groupID)", conversationID: groupID, text: "早期成员的摘要",
            coveredUntil: previous.createdAt.addingTimeInterval(-1), createdAt: .now
        ))
        try selectGroupMembers(["one", "two", "three"], groupID: groupID, fixture: fixture)

        try fixture.viewModel.sendMessage("当前成员的文字", conversationID: groupID, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: groupID) }

        let request = try XCTUnwrap(fixture.client.requests.first)
        XCTAssertTrue(request.transcript.contains { $0.contains("当前成员的文字") })
        XCTAssertFalse(request.transcript.contains { $0.contains("早期成员的文字") })
        XCTAssertFalse(request.systemPrompt.contains("早期成员的摘要"))
        XCTAssertTrue(try repository.fetchMessages(conversationID: groupID).contains(previous))
    }

    func testReturningMemberKeepsSharedHistoryButMissesMessagesFromTheirAbsence() async throws {
        let fixture = try makeGroupFixture(steps: [.success("当前回复")])
        defer { fixture.cleanup() }
        let repository = fixture.dependencies.conversationRepository
        let groupID = try prepareGroup(fixture: fixture)
        try repository.save(makeGroupMessage(
            id: "before", conversationID: groupID, senderID: currentUser.id,
            senderName: currentUser.name, role: .user, text: "所有成员在场"
        ))
        try selectGroupMembers(["one", "two"], groupID: groupID, fixture: fixture)
        try repository.save(makeGroupMessage(
            id: "absence", conversationID: groupID, senderID: currentUser.id,
            senderName: currentUser.name, role: .user, text: "只有两名成员在场"
        ))
        try selectGroupMembers(["three", "two", "one"], groupID: groupID, fixture: fixture)

        try fixture.viewModel.sendMessage("欢迎回来", conversationID: groupID, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: groupID) }

        let request = try XCTUnwrap(fixture.client.requests.first)
        XCTAssertTrue(request.transcript.contains { $0.contains("所有成员在场") })
        XCTAssertFalse(request.transcript.contains { $0.contains("只有两名成员在场") })
        XCTAssertTrue(request.transcript.contains { $0.contains("欢迎回来") })
    }

    func testVisionUsesOwningUserEntryAndDropsImagesForANewAudience() async throws {
        let fixture = try makeGroupFixture(steps: [.success("第一位回复"), .success("第二位回复"), .success("新的回复")])
        defer { fixture.cleanup() }
        let groupID = try prepareGroup(fixture: fixture)
        try fixture.viewModel.updateGroup(conversationID: groupID, settings: GroupConversationSettings(
            title: "群聊", participantIDs: ["one", "two"], replyMode: .everyone, selectedResponderID: nil
        ))
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let image = try fixture.viewModel.prepareImage(png)
        try await fixture.viewModel.sendMessage(
            "", images: [image], forceImageGeneration: false, conversationID: groupID, user: currentUser
        )
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: groupID) }
        let repository = fixture.dependencies.conversationRepository
        let userMessage = try XCTUnwrap(repository.fetchMessages(conversationID: groupID).first { $0.role == .user })
        XCTAssertEqual(fixture.client.requests.map(\.imageSourceIDs), [[userMessage.id], [userMessage.id]])

        try selectGroupMembers(["one", "two", "three"], groupID: groupID, fixture: fixture)
        try fixture.viewModel.startResponseGeneration(conversationID: groupID, replacingMessageID: nil)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: groupID) }
        XCTAssertEqual(fixture.client.requests.count, 3)
        XCTAssertTrue(try XCTUnwrap(fixture.client.requests.last).imageSourceIDs.isEmpty)
        XCTAssertTrue(try repository.fetchMessages(conversationID: groupID).contains(userMessage))
    }

    func testGroupRequestRechecksRecipientsAfterAwaitingContext() async throws {
        let lifeContext = SuspendedGroupLifeContext()
        let fixture = try makeGroupFixture(steps: [.success("不应发送")], lifeContext: lifeContext)
        defer { fixture.cleanup() }
        let groupID = try prepareGroup(fixture: fixture)
        try selectGroupMembers(["one", "two"], groupID: groupID, fixture: fixture)
        try fixture.viewModel.sendMessage("在准备上下文时变更成员", conversationID: groupID, user: currentUser)
        await lifeContext.waitUntilStarted()

        let repository = fixture.dependencies.conversationRepository
        do {
            var group = try XCTUnwrap(repository.conversation(id: groupID))
            group.participantIDs.append("three")
            group.participantOrder = group.participantIDs
            try repository.save(group)
        } catch {
            lifeContext.resume()
            throw error
        }
        lifeContext.resume()
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: groupID) }

        XCTAssertTrue(fixture.client.requests.isEmpty)
        XCTAssertEqual(try repository.fetchMessages(conversationID: groupID).map(\.role), [.user])
    }

    func testGroupSettingsPersistRenameMemberChangesOrderAndSelectedResponder() throws {
        let fixture = try makeGroupFixture(steps: [])
        defer { fixture.cleanup() }
        let groupID = try prepareGroup(fixture: fixture)

        try fixture.viewModel.updateGroup(
            conversationID: groupID,
            settings: GroupConversationSettings(
                title: "  新群名  ",
                participantIDs: ["three", "one"],
                replyMode: .selected,
                selectedResponderID: "three"
            )
        )

        let stored = try XCTUnwrap(
            fixture.dependencies.conversationRepository.conversation(id: groupID)
        )
        XCTAssertEqual(stored.title, "新群名")
        XCTAssertEqual(stored.participantIDs, ["three", "one"])
        XCTAssertEqual(stored.participantOrder, ["three", "one"])
        XCTAssertEqual(stored.groupReplyMode, .selected)
        XCTAssertEqual(stored.selectedResponderID, "three")
        XCTAssertEqual(fixture.viewModel.conversation(id: groupID)?.participantIDs, ["three", "one"])
    }

    func testGroupSettingsRejectFewerThanTwoMembersAndInvalidSelectedResponder() throws {
        let fixture = try makeGroupFixture(steps: [])
        defer { fixture.cleanup() }
        let groupID = try prepareGroup(fixture: fixture)

        XCTAssertThrowsError(try fixture.viewModel.updateGroup(
            conversationID: groupID,
            settings: GroupConversationSettings(
                title: "群聊",
                participantIDs: ["one"],
                replyMode: .automatic,
                selectedResponderID: nil
            )
        ))
        XCTAssertThrowsError(try fixture.viewModel.updateGroup(
            conversationID: groupID,
            settings: GroupConversationSettings(
                title: "群聊",
                participantIDs: ["one", "two"],
                replyMode: .selected,
                selectedResponderID: "three"
            )
        ))
    }

    func testAutomaticModeRunsOnlyNamedResponders() async throws {
        let fixture = try makeGroupFixture(steps: [.success("蓝回复"), .success("橙回复")])
        defer { fixture.cleanup() }
        let groupID = try prepareGroup(fixture: fixture)

        try fixture.viewModel.sendMessage(
            "阿蓝和阿橙，你们怎么看？",
            conversationID: groupID,
            user: currentUser
        )
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: groupID) }

        let assistantMessages = try fixture.dependencies.conversationRepository
            .fetchMessages(conversationID: groupID)
            .filter { $0.role == .assistant }
        XCTAssertEqual(assistantMessages.map(\.senderID), ["one", "two"])
        XCTAssertEqual(assistantMessages.map(\.text), ["蓝回复", "橙回复"])
        XCTAssertEqual(fixture.client.requests.count, 2)
    }

    func testSelectedModeUsesCharacterModelOverride() async throws {
        let fixture = try makeGroupFixture(steps: [.success("指定回复")])
        defer { fixture.cleanup() }
        let groupID = try prepareGroup(fixture: fixture)
        try fixture.viewModel.updateGroup(
            conversationID: groupID,
            settings: GroupConversationSettings(
                title: "指定模式",
                participantIDs: ["one", "two", "three"],
                replyMode: .selected,
                selectedResponderID: "two"
            )
        )

        try fixture.viewModel.sendMessage("请回复", conversationID: groupID, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: groupID) }

        let request = try XCTUnwrap(fixture.client.requests.first)
        XCTAssertEqual(fixture.client.requests.count, 1)
        XCTAssertEqual(request.modelName, "override-two")
        XCTAssertTrue(request.systemPrompt.contains("You are 阿橙"))
        let assistant = try XCTUnwrap(
            fixture.dependencies.conversationRepository.fetchMessages(conversationID: groupID).last
        )
        XCTAssertEqual(assistant.senderID, "two")
    }

    func testEveryoneModeRepliesInCurrentMemberOrder() async throws {
        let fixture = try makeGroupFixture(steps: [
            .success("绿回复"), .success("蓝回复"), .success("橙回复")
        ])
        defer { fixture.cleanup() }
        let groupID = try prepareGroup(fixture: fixture)
        try fixture.viewModel.updateGroup(
            conversationID: groupID,
            settings: GroupConversationSettings(
                title: "全员模式",
                participantIDs: ["three", "one", "two"],
                replyMode: .everyone,
                selectedResponderID: nil
            )
        )

        try fixture.viewModel.sendMessage("大家请回复", conversationID: groupID, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: groupID) }

        let assistantMessages = try fixture.dependencies.conversationRepository
            .fetchMessages(conversationID: groupID)
            .filter { $0.role == .assistant }
        XCTAssertEqual(assistantMessages.map(\.senderID), ["three", "one", "two"])
        XCTAssertEqual(fixture.client.requests.map(\.modelName), ["chat-model", "chat-model", "override-two"])
    }

    func testModelFailureIsRetryableAndDoesNotPreventLaterResponders() async throws {
        let fixture = try makeGroupFixture(steps: [
            .failure(.serviceUnavailable), .success("第二位成功"), .success("第三位成功")
        ])
        defer { fixture.cleanup() }
        let groupID = try prepareGroup(fixture: fixture)
        try setEveryoneMode(groupID: groupID, fixture: fixture)

        try fixture.viewModel.sendMessage("继续", conversationID: groupID, user: currentUser)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: groupID) }

        let assistants = try fixture.dependencies.conversationRepository
            .fetchMessages(conversationID: groupID)
            .filter { $0.role == .assistant }
        XCTAssertEqual(assistants.map(\.status), [.failed, .sent, .sent])
        XCTAssertEqual(assistants.map(\.senderID), ["one", "two", "three"])
        XCTAssertEqual(fixture.client.requests.count, 3)
        XCTAssertEqual(
            fixture.viewModel.generationError(conversationID: groupID),
            ModelServiceError.serviceUnavailable.localizedDescription
        )
    }

    func testStoppingGroupTurnCancelsCurrentStreamAndNeverStartsQueuedResponders() async throws {
        let fixture = try makeGroupFixture(steps: [
            .suspended("部分回复"), .success("不应开始"), .success("也不应开始")
        ])
        defer { fixture.cleanup() }
        let groupID = try prepareGroup(fixture: fixture)
        try setEveryoneMode(groupID: groupID, fixture: fixture)

        try fixture.viewModel.sendMessage("开始", conversationID: groupID, user: currentUser)
        await waitUntil {
            fixture.viewModel.messages(conversationID: groupID).contains { message in
                message.text == "部分回复"
            }
        }
        fixture.viewModel.stopGeneration(conversationID: groupID)
        await waitUntil { fixture.client.terminationCount == 1 }
        for _ in 0..<20 { await Task.yield() }

        XCTAssertFalse(fixture.viewModel.isGenerating(conversationID: groupID))
        XCTAssertEqual(fixture.client.requests.count, 1)
        let assistants = try fixture.dependencies.conversationRepository
            .fetchMessages(conversationID: groupID)
            .filter { $0.role == .assistant }
        XCTAssertEqual(assistants.map(\.text), ["部分回复"])
        XCTAssertEqual(assistants.map(\.status), [.sent])
    }

    private var currentUser: PersonSummary {
        PersonSummary(
            id: EverlyUserProfile.currentUserID,
            name: "用户",
            shortName: "用",
            status: "",
            relationship: "",
            note: "",
            avatarStyle: .graphite,
            isOnline: true
        )
    }

    private func prepareGroup(fixture: GroupFixture) throws -> String {
        let characters = [
            makeGroupCharacter(id: "one", name: "阿蓝", persona: "音乐爱好者"),
            makeGroupCharacter(
                id: "two",
                name: "阿橙",
                persona: "电影爱好者",
                modelOverride: "override-two"
            ),
            makeGroupCharacter(id: "three", name: "阿绿", persona: "旅行爱好者")
        ]
        for character in characters {
            try fixture.dependencies.characterRepository.save(character)
        }
        try fixture.dependencies.modelConfigurationRepository.save(groupChatConfiguration())
        fixture.viewModel.load()
        return try fixture.viewModel.createGroup(participants: characters.map(groupPerson))
    }

    private func setEveryoneMode(groupID: String, fixture: GroupFixture) throws {
        try fixture.viewModel.updateGroup(
            conversationID: groupID,
            settings: GroupConversationSettings(
                title: "全员模式",
                participantIDs: ["one", "two", "three"],
                replyMode: .everyone,
                selectedResponderID: nil
            )
        )
    }

    private func selectGroupMembers(_ ids: [String], groupID: String, fixture: GroupFixture) throws {
        try fixture.viewModel.updateGroup(
            conversationID: groupID,
            settings: GroupConversationSettings(
                title: "群聊", participantIDs: ids, replyMode: .selected, selectedResponderID: ids.first
            )
        )
    }

    private func makeGroupFixture(
        steps: [RecordingGroupChatClient.Step], lifeContext: (any LifeContextProviding)? = nil
    ) throws -> GroupFixture {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyGroupTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let client = RecordingGroupChatClient(steps: steps)
        let dependencies = try AppDependencies.inMemory(
            applicationSupportURL: rootURL,
            chatCompletion: client
        )
        let viewModel = MessagesFeatureViewModel(
            conversationRepository: dependencies.conversationRepository,
            attachmentRepository: dependencies.attachmentRepository,
            chatContentDeletionRepository: dependencies.chatContentDeletionRepository,
            chatMediaMessageRepository: dependencies.chatMediaMessageRepository,
            characterRepository: dependencies.characterRepository,
            memoryRepository: dependencies.memoryRepository,
            confirmedRelationships: dependencies.confirmedRelationshipRepository,
            profileRepository: dependencies.profileRepository,
            modelConfigurationRepository: dependencies.modelConfigurationRepository,
            chatClient: client,
            imageService: dependencies.chatImageService,
            insightMaintainer: GroupInsightMaintainerStub(),
            lifeContextProvider: lifeContext
        )
        return GroupFixture(
            dependencies: dependencies,
            viewModel: viewModel,
            client: client,
            rootURL: rootURL
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 2,
        condition: @escaping @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            await Task.yield()
        }
        XCTAssertTrue(condition())
    }
}

private func makeGroupCharacter(
    id: String,
    name: String,
    persona: String,
    modelOverride: String? = nil
) -> EverlyCharacter {
    EverlyCharacter(
        id: id,
        name: name,
        avatarPath: nil,
        status: "在线",
        persona: persona,
        scenario: "群聊",
        firstMessage: "",
        exampleDialogue: "",
        systemPrompt: "",
        lorebookJSON: nil,
        alternateGreetings: [],
        extensionsJSON: nil,
        avatarStyle: AvatarStyle.blue.rawValue,
        isArchived: false,
        chatModelOverride: modelOverride,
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
        updatedAt: .now
    )
}

private func groupPerson(_ character: EverlyCharacter) -> PersonSummary {
    PersonSummary(
        id: character.id,
        name: character.name,
        shortName: String(character.name.prefix(1)),
        status: character.status,
        relationship: "初识",
        note: character.persona,
        avatarStyle: .blue,
        isOnline: true
    )
}

private func makeGroupConversation(
    participantIDs: [String],
    mode: GroupReplyMode
) -> EverlyConversation {
    EverlyConversation(
        id: "group",
        title: "群聊",
        kind: .group,
        participantIDs: participantIDs,
        participantOrder: participantIDs,
        groupReplyMode: mode,
        selectedResponderID: nil,
        generatesVoiceReplies: false,
        isPinned: false,
        lastReadAt: .now,
        createdAt: .now,
        updatedAt: .now
    )
}

private func makeGroupMessage(
    id: String,
    conversationID: String,
    senderID: String,
    senderName: String,
    role: ChatRole,
    text: String
) -> EverlyMessage {
    EverlyMessage(
        id: id,
        conversationID: conversationID,
        senderID: senderID,
        senderName: senderName,
        role: role,
        text: text,
        status: .sent,
        errorCode: nil,
        attachmentIDs: [],
        replacesMessageID: nil,
        createdAt: .now,
        updatedAt: .now
    )
}

private func groupChatConfiguration() -> ModelServiceConfiguration {
    ModelServiceConfiguration(
        capability: .chat,
        baseURL: "https://example.com/v1",
        apiKey: "",
        modelName: "chat-model",
        isEnabled: true,
        followsChatConfiguration: false,
        updatedAt: .now
    )
}

@MainActor
private final class GroupInsightMaintainerStub: ConversationInsightMaintaining {
    func process(conversationID: String, characterID: String) async throws -> Bool { false }
}

@MainActor
private final class SuspendedGroupLifeContext: LifeContextProviding {
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?

    func currentSummary() async -> String? {
        await withCheckedContinuation { continuation in
            release = continuation
            startWaiter?.resume()
            startWaiter = nil
        }
        return nil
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

private final class RecordingGroupChatClient: ChatCompletionStreaming, @unchecked Sendable {
    enum Step {
        case success(String)
        case failure(ModelServiceError)
        case suspended(String?)
    }

    struct Request: Equatable {
        let modelName: String
        let systemPrompt: String
        let transcript: [String]
        let imageSourceIDs: [String]
    }

    private let lock = NSLock()
    private var steps: [Step]
    private var storedRequests: [Request] = []
    private var storedTerminationCount = 0

    init(steps: [Step]) {
        self.steps = steps
    }

    var requests: [Request] { locked { storedRequests } }
    var terminationCount: Int { locked { storedTerminationCount } }

    func streamCompletion(
        configuration: ModelServiceConfiguration,
        messages: [ChatCompletionMessage]
    ) -> AsyncThrowingStream<String, Error> {
        let step: Step = locked {
            storedRequests.append(Request(
                modelName: configuration.modelName,
                systemPrompt: messages.first?.content ?? "",
                transcript: messages.dropFirst().map(\.content),
                imageSourceIDs: messages.filter { !$0.images.isEmpty }.map { $0.sourceMessageID ?? "" }
            ))
            return steps.isEmpty ? .failure(.invalidResponse) : steps.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            switch step {
            case .success(let text):
                continuation.yield(text)
                continuation.finish()
            case .failure(let error):
                continuation.finish(throwing: error)
            case .suspended(let initialText):
                if let initialText { continuation.yield(initialText) }
                continuation.onTermination = { [weak self] _ in
                    self?.locked { self?.storedTerminationCount += 1 }
                }
            }
        }
    }

    @discardableResult
    private func locked<T>(_ operation: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return operation()
    }
}

private struct GroupFixture {
    let dependencies: AppDependencies
    let viewModel: MessagesFeatureViewModel
    let client: RecordingGroupChatClient
    let rootURL: URL

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}
