import Foundation
import XCTest
@testable import Everly

@MainActor
final class AppShellViewModelTests: XCTestCase {
    func testLoadingFreshStoreProducesEmptyApplicationState() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let viewModel = AppShellViewModel(dependencies: fixture.dependencies)

        viewModel.load()

        XCTAssertEqual(viewModel.conversations, [])
        XCTAssertEqual(viewModel.people, [])
        XCTAssertEqual(viewModel.moments, [])
        XCTAssertEqual(viewModel.savedMomentCount, 0)
        XCTAssertEqual(viewModel.loadState, .loaded)
        XCTAssertEqual(viewModel.currentUser.id, EverlyUserProfile.currentUserID)
    }

    func testSelectingSectionClosesSidebar() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let viewModel = AppShellViewModel(dependencies: fixture.dependencies)
        viewModel.presentSidebar()

        viewModel.select(.relationships)

        XCTAssertEqual(viewModel.selectedSection, .relationships)
        XCTAssertFalse(viewModel.isSidebarPresented)
    }

    func testCharacterAndRelationshipDetailsHaveSeparateBackStacks() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let viewModel = AppShellViewModel(dependencies: fixture.dependencies)
        viewModel.select(.relationships)
        viewModel.openRelationship(id: "relationship")
        viewModel.select(.characters)
        viewModel.openRelationship(id: "character")

        XCTAssertTrue(viewModel.isPresentingSecondaryPage)
        viewModel.navigateBackFromCurrentSection(animated: false)
        XCTAssertTrue(viewModel.characterPath.isEmpty)
        XCTAssertEqual(viewModel.relationshipPath, [.person("relationship")])

        viewModel.presentSidebar()
        viewModel.openPersonalArea(.settings, route: .about)
        XCTAssertEqual(viewModel.selectedSection, .settings)
        XCTAssertFalse(viewModel.isSidebarPresented)
        viewModel.navigateBackFromCurrentSection(animated: false)
        XCTAssertFalse(viewModel.isPresentingSecondaryPage)
    }

    func testSecondaryRoutesUseBackNavigationInsteadOfDrawer() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let viewModel = AppShellViewModel(dependencies: fixture.dependencies)

        viewModel.messagePath = [.conversation("conversation")]
        XCTAssertTrue(viewModel.isPresentingSecondaryPage)
        viewModel.navigateBackFromCurrentSection()
        XCTAssertTrue(viewModel.messagePath.isEmpty)

        viewModel.selectedSection = .relationships
        viewModel.relationshipPath = [.person("person")]
        XCTAssertTrue(viewModel.isPresentingSecondaryPage)
        viewModel.navigateBackFromCurrentSection()
        XCTAssertTrue(viewModel.relationshipPath.isEmpty)

        viewModel.selectedSection = .profile
        viewModel.profilePath = [.modelServices]
        XCTAssertTrue(viewModel.isPresentingSecondaryPage)
        viewModel.navigateBackFromCurrentSection()
        XCTAssertTrue(viewModel.profilePath.isEmpty)

        XCTAssertFalse(viewModel.isSidebarPresented)
        XCTAssertFalse(viewModel.isPresentingSecondaryPage)
    }

    func testGesturePolicyUsesMomentumAndRequiresTheLeadingEdgeForBack() {
        XCTAssertTrue(AppShellGesturePolicy.shouldPresentDrawer(
            startProgress: 0,
            predictedEndTranslation: 190,
            drawerWidth: 300
        ))
        XCTAssertFalse(AppShellGesturePolicy.shouldPresentDrawer(
            startProgress: 0,
            predictedEndTranslation: 90,
            drawerWidth: 300
        ))
        XCTAssertTrue(AppShellGesturePolicy.canBeginBackGesture(startX: 20, translation: 30))
        XCTAssertFalse(AppShellGesturePolicy.canBeginBackGesture(startX: 80, translation: 30))
        XCTAssertTrue(AppShellGesturePolicy.shouldNavigateBack(
            translation: 35,
            predictedEndTranslation: 150,
            containerWidth: 390
        ))
    }

    func testAutomationSettingsOpenWithoutChangingOtherRoutes() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let viewModel = AppShellViewModel(dependencies: fixture.dependencies)

        viewModel.openProfileRoute(.modelServices)
        XCTAssertEqual(viewModel.profilePath, [.modelServices])
        viewModel.popProfileRoute()

        viewModel.openProfileRoute(.notifications)

        XCTAssertEqual(viewModel.profilePath, [.notifications])
        XCTAssertNil(viewModel.presentedError)
        XCTAssertEqual(viewModel.automationSettingsFeature.preferences, AutomationPreferences())
    }

    func testCreatingConversationAndMessagePersistsThroughReload() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        try fixture.dependencies.characterRepository.save(makeCharacter(id: "character-1", name: "沈知遥"))
        try fixture.dependencies.modelConfigurationRepository.save(ModelServiceConfiguration(
            capability: .chat,
            baseURL: "https://example.com/v1",
            apiKey: "",
            modelName: "test-model",
            isEnabled: true,
            followsChatConfiguration: false,
            updatedAt: .now
        ))
        let viewModel = AppShellViewModel(dependencies: fixture.dependencies)
        viewModel.load()

        guard let person = viewModel.people.first else {
            XCTFail("Expected the persisted character to be presented")
            return
        }
        viewModel.openConversation(with: person)
        guard let conversationID = viewModel.conversations.first?.id else {
            XCTFail("Expected a persisted conversation")
            return
        }

        viewModel.sendMessage("  晚安  ", to: conversationID)
        await waitUntil { !viewModel.messagesFeature.isGenerating(conversationID: conversationID) }
        viewModel.reload()

        XCTAssertEqual(viewModel.messages(for: conversationID).map(\.text), ["晚安", "这是本地测试回复"])
        XCTAssertEqual(
            try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID).map(\.text),
            ["晚安", "这是本地测试回复"]
        )
    }

    func testPublishingAndLikingMomentPersists() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let viewModel = AppShellViewModel(dependencies: fixture.dependencies)
        viewModel.load()

        let didPublish = await viewModel.publishMoment(
            MomentComposerDraft(text: "  今天很好。 ")
        )
        XCTAssertTrue(didPublish)
        guard let momentID = viewModel.moments.first?.id else {
            XCTFail("Expected a persisted moment")
            return
        }
        viewModel.toggleLike(momentID: momentID)
        viewModel.reload()

        XCTAssertEqual(viewModel.moments.first?.text, "今天很好。")
        XCTAssertTrue(viewModel.likedMomentIDs.contains(momentID))
    }

    func testBecomingInactiveCancelsActiveChatWork() async throws {
        let chatClient = AppShellSuspendedChatClient()
        let voiceRecorder = AppShellVoiceRecorderStub()
        let fixture = try makeFixture(chatCompletion: chatClient, voiceRecorder: voiceRecorder)
        defer { fixture.cleanup() }
        try fixture.dependencies.characterRepository.save(makeCharacter(id: "character-inactive", name: "知夏"))
        try fixture.dependencies.modelConfigurationRepository.save(ModelServiceConfiguration(
            capability: .chat,
            baseURL: "https://example.com/v1",
            apiKey: "",
            modelName: "test-model",
            isEnabled: true,
            followsChatConfiguration: false,
            updatedAt: .now
        ))
        let viewModel = AppShellViewModel(dependencies: fixture.dependencies)
        viewModel.load()
        let person = try XCTUnwrap(viewModel.people.first)
        viewModel.openConversation(with: person)
        let conversationID = try XCTUnwrap(viewModel.conversations.first?.id)

        viewModel.sendMessage("稍后再聊", to: conversationID)
        await waitUntil { chatClient.hasStarted }
        try voiceRecorder.start()
        viewModel.messagesFeature.markRecordingStarted()
        viewModel.applicationDidBecomeInactive()
        await waitUntil { chatClient.terminationCount == 1 }

        XCTAssertFalse(viewModel.messagesFeature.isGenerating(conversationID: conversationID))
        XCTAssertFalse(voiceRecorder.isRecording)
        XCTAssertEqual(voiceRecorder.cancelCount, 1)
        XCTAssertEqual(viewModel.messagesFeature.voiceRecordingState, .idle)
        XCTAssertEqual(
            try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID).map(\.text),
            ["稍后再聊"]
        )
    }

    func testClearingChatsCancelsActiveGenerationBeforeDeletingRecords() async throws {
        let chatClient = AppShellSuspendedChatClient()
        let fixture = try makeFixture(chatCompletion: chatClient)
        defer { fixture.cleanup() }
        try fixture.dependencies.characterRepository.save(makeCharacter(id: "character-clear", name: "知夏"))
        try fixture.dependencies.modelConfigurationRepository.save(ModelServiceConfiguration(
            capability: .chat,
            baseURL: "https://example.com/v1",
            apiKey: "",
            modelName: "test-model",
            isEnabled: true,
            followsChatConfiguration: false,
            updatedAt: .now
        ))
        let viewModel = AppShellViewModel(dependencies: fixture.dependencies)
        viewModel.load()
        let person = try XCTUnwrap(viewModel.people.first)
        viewModel.openConversation(with: person)
        let conversationID = try XCTUnwrap(viewModel.conversations.first?.id)
        viewModel.sendMessage("删除前停止", to: conversationID)
        await waitUntil { chatClient.hasStarted }

        let didClear = await viewModel.clearLocalData(
            categories: [.chats],
            deletesAllBusinessData: false
        )

        XCTAssertTrue(didClear)
        XCTAssertEqual(chatClient.terminationCount, 1)
        XCTAssertFalse(viewModel.messagesFeature.isGenerating(conversationID: conversationID))
        XCTAssertTrue(try fixture.dependencies.conversationRepository.fetchConversations().isEmpty)
        XCTAssertTrue(
            try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID).isEmpty
        )
    }

    func testFreeAccountCannotStartLiveCall() throws {
        let authorization = AppShellDeferredMicrophone()
        let fixture = try makeFixture(microphoneAccessAuthorizer: authorization, subscriptionTier: .free)
        defer { fixture.cleanup() }
        let viewModel = AppShellViewModel(dependencies: fixture.dependencies)
        let conversationID = try openVoiceCallConversation(in: viewModel, fixture: fixture)

        viewModel.startVoiceCall(conversationID: conversationID)

        XCTAssertNil(viewModel.voiceCallTitle)
        XCTAssertEqual(authorization.pendingCount, 0)
        XCTAssertEqual(viewModel.presentedError, SubscriptionFeature.voiceCall.localizedDescription)
    }

    func testCallWaitsForActiveSceneAfterMicrophoneGrant() async throws {
        let authorization = AppShellDeferredMicrophone()
        let audio = TestCallAudio()
        let fixture = try makeFixture(microphoneAccessAuthorizer: authorization, voiceCallAudio: audio)
        defer { fixture.cleanup() }
        let viewModel = AppShellViewModel(dependencies: fixture.dependencies)
        let conversationID = try openVoiceCallConversation(in: viewModel, fixture: fixture)
        defer { viewModel.dismissVoiceCall() }

        viewModel.startVoiceCall(conversationID: conversationID)
        await waitUntil { authorization.pendingCount == 1 }
        viewModel.applicationDidBecomeInactive()
        authorization.grantNextRequest()
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(viewModel.voiceCall.phase, .preparing)
        XCTAssertEqual(audio.starts, 0)

        await viewModel.applicationDidBecomeActive()
        await waitUntil { viewModel.voiceCall.phase == .listening }
        XCTAssertEqual(audio.starts, 1)
        viewModel.applicationDidBecomeInactive()
        XCTAssertEqual(viewModel.voiceCall.phase, .ended)
        XCTAssertEqual(audio.stops, 1)
    }

    func testCallBackgroundInvalidatesLateGrantAndAllowsRedial() async throws {
        let authorization = AppShellDeferredMicrophone()
        let audio = TestCallAudio()
        let fixture = try makeFixture(microphoneAccessAuthorizer: authorization, voiceCallAudio: audio)
        defer { fixture.cleanup() }
        let viewModel = AppShellViewModel(dependencies: fixture.dependencies)
        let conversationID = try openVoiceCallConversation(in: viewModel, fixture: fixture)
        defer { viewModel.dismissVoiceCall() }

        viewModel.startVoiceCall(conversationID: conversationID)
        await waitUntil { authorization.pendingCount == 1 }
        viewModel.applicationDidEnterBackground()
        XCTAssertEqual(viewModel.voiceCall.phase, .ended)
        viewModel.dismissVoiceCall()
        viewModel.startVoiceCall(conversationID: conversationID)
        XCTAssertNil(viewModel.voiceCallTitle)

        await viewModel.applicationDidBecomeActive()
        viewModel.startVoiceCall(conversationID: conversationID)
        await waitUntil { authorization.pendingCount == 2 }
        authorization.grantNextRequest()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(viewModel.voiceCall.phase, .preparing)
        XCTAssertEqual(audio.starts, 0)

        authorization.grantNextRequest()
        await waitUntil { viewModel.voiceCall.phase == .listening }
        XCTAssertEqual(audio.starts, 1)
    }

    private func openVoiceCallConversation(in viewModel: AppShellViewModel, fixture: TestFixture) throws -> String {
        try fixture.dependencies.characterRepository.save(makeCharacter(id: "character-call", name: "知夏", ttsVoice: "test-voice"))
        for capability in [ModelCapability.chat, .speechRecognition, .speechSynthesis] {
            try fixture.dependencies.modelConfigurationRepository.save(ModelServiceConfiguration(
                capability: capability,
                baseURL: "https://example.com/v1",
                apiKey: "",
                modelName: "test-model",
                isEnabled: true,
                followsChatConfiguration: false,
                updatedAt: .now
            ))
        }
        viewModel.load()
        viewModel.openConversation(with: try XCTUnwrap(viewModel.people.first))
        return try XCTUnwrap(viewModel.conversations.first?.id)
    }

    private func makeFixture(
        chatCompletion: any ChatCompletionStreaming = UITestingChatCompletionClient(behavior: .success),
        voiceRecorder: (any VoiceRecording)? = nil,
        microphoneAccessAuthorizer: any MicrophoneAccessAuthorizing = MicrophoneAccessService(),
        voiceCallAudio: (any VoiceCallAudio)? = nil,
        subscriptionTier: SubscriptionTier = .ultra
    ) throws -> TestFixture {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        return TestFixture(
            dependencies: try AppDependencies.inMemory(
                applicationSupportURL: rootURL,
                chatCompletion: chatCompletion,
                microphoneAccessAuthorizer: microphoneAccessAuthorizer,
                voiceRecorder: voiceRecorder,
                voiceCallAudio: voiceCallAudio,
                accountSession: AccountSessionStore(fixtureTier: subscriptionTier)
            ),
            rootURL: rootURL
        )
    }

    private func makeCharacter(id: String, name: String, ttsVoice: String? = nil) -> EverlyCharacter {
        EverlyCharacter(
            id: id,
            name: name,
            avatarPath: nil,
            status: "",
            persona: "",
            scenario: "",
            firstMessage: "",
            exampleDialogue: "",
            systemPrompt: "",
            lorebookJSON: nil,
            alternateGreetings: [],
            extensionsJSON: nil,
            avatarStyle: AvatarStyle.rose.rawValue,
            isArchived: false,
            chatModelOverride: nil,
            ttsVoice: ttsVoice,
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

@MainActor
private final class AppShellDeferredMicrophone: MicrophoneAccessAuthorizing {
    private var requests: [CheckedContinuation<MicrophoneAccessResult, Never>] = []
    var pendingCount: Int { requests.count }

    func requestAccess() async -> MicrophoneAccessResult {
        await withCheckedContinuation { requests.append($0) }
    }

    func grantNextRequest() {
        guard !requests.isEmpty else {
            XCTFail("Expected a pending microphone request")
            return
        }
        requests.removeFirst().resume(returning: .granted)
    }
}

@MainActor
private final class AppShellVoiceRecorderStub: VoiceRecording {
    private(set) var isRecording = false
    private(set) var cancelCount = 0

    func start() throws {
        isRecording = true
    }

    func finish() async throws -> RecordedVoice {
        isRecording = false
        return RecordedVoice(
            data: Data("audio".utf8),
            mimeType: "audio/mp4",
            fileExtension: "m4a",
            duration: 1
        )
    }

    func cancel() {
        cancelCount += 1
        isRecording = false
    }
}

private final class AppShellSuspendedChatClient: ChatCompletionStreaming, @unchecked Sendable {
    private let lock = NSLock()
    private var storedTerminationCount = 0
    private var started = false

    var hasStarted: Bool {
        lock.withLock { started }
    }

    var terminationCount: Int {
        lock.withLock { storedTerminationCount }
    }

    func streamCompletion(
        configuration: ModelServiceConfiguration,
        messages: [ChatCompletionMessage]
    ) -> AsyncThrowingStream<String, Error> {
        lock.withLock { started = true }
        return AsyncThrowingStream { continuation in
            continuation.onTermination = { [weak self] _ in
                self?.lock.withLock { self?.storedTerminationCount += 1 }
            }
        }
    }
}

private struct TestFixture {
    let dependencies: AppDependencies
    let rootURL: URL

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}
