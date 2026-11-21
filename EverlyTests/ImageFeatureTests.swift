import Foundation
import ImageIO
import XCTest
@testable import Everly

final class ImageRequestBoundaryTests: XCTestCase {
    func testVisionRequestEncodesTextAndImageDataURLWithoutExtraParameters() throws {
        let client = OpenAICompatibleChatClient(
            transport: ImageFeatureSSETransport(statusCode: 200, lines: [])
        )
        let imageData = Data([0x01, 0x02, 0x03])
        let request = try client.makeRequest(
            configuration: imageConfiguration(capability: .vision, model: "vision-model"),
            messages: [ChatCompletionMessage(
                role: .user,
                content: "描述图片",
                images: [ChatCompletionImage(mimeType: "image/png", data: imageData)]
            )]
        )

        let bodyData = try XCTUnwrap(request.httpBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["model", "messages", "stream"])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let content = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, 2)
        XCTAssertEqual(content[0]["type"] as? String, "text")
        XCTAssertEqual(content[0]["text"] as? String, "描述图片")
        XCTAssertEqual(content[1]["type"] as? String, "image_url")
        let imageURL = try XCTUnwrap(content[1]["image_url"] as? [String: String])
        XCTAssertEqual(imageURL["url"], "data:image/png;base64,\(imageData.base64EncodedString())")
    }

    func testImageGeneratorUsesOnlyModelAndPromptAndAcceptsBase64() async throws {
        let png = try XCTUnwrap(imageFeaturePNG())
        let performer = ImageRequestPerformer(
            response: Data(#"{"data":[{"b64_json":"\#(png.base64EncodedString())"}]}"#.utf8)
        )
        let generator = OpenAICompatibleImageGenerator(
            requestPerformer: performer,
            downloader: ImageDownloaderStub(payload: GeneratedImagePayload(data: png, mimeType: "image/png"))
        )

        let result = try await generator.generateImage(
            configuration: imageConfiguration(capability: .imageGeneration, model: "image-model"),
            prompt: "一片湖"
        )

        XCTAssertEqual(result.data, png)
        XCTAssertEqual(result.mimeType, "image/png")
        let captured = await performer.capturedRequest()
        XCTAssertEqual(captured?.path, "images/generations")
        let bodyData = try XCTUnwrap(captured?.body)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["model", "prompt"])
        XCTAssertEqual(body["model"] as? String, "image-model")
        XCTAssertEqual(body["prompt"] as? String, "一片湖")
    }

    func testTextImageRequestPreservesFixedAppearanceAcrossDifferentScenes() async throws {
        let png = try XCTUnwrap(imageFeaturePNG())
        let performer = ImageRequestPerformer(
            response: Data(#"{"data":[{"b64_json":"\#(png.base64EncodedString())"}]}"#.utf8)
        )
        let generator = OpenAICompatibleImageGenerator(requestPerformer: performer)
        let configuration = imageConfiguration(capability: .imageGeneration, model: "image-model")
        let appearance = "虚构成年角色：银色短发、琥珀色眼睛、左眉小疤痕。"

        for scene in ["清晨的雨中车站，侧脸。", "夜晚的室内书店，正脸。"] {
            let prompt = "\(appearance)\n\(scene)"
            _ = try await generator.generateImage(configuration: configuration, prompt: prompt)

            let captured = await performer.capturedRequest()
            XCTAssertEqual(captured?.path, "images/generations")
            let bodyData = try XCTUnwrap(captured?.body)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: String])
            XCTAssertEqual(body, ["model": configuration.modelName, "prompt": prompt])
        }
    }

    func testImageGeneratorDownloadsURLAndRejectsInvalidBase64Image() async throws {
        let png = try XCTUnwrap(imageFeaturePNG())
        let downloader = ImageDownloaderStub(payload: GeneratedImagePayload(data: png, mimeType: "image/png"))
        let URLPerformer = ImageRequestPerformer(
            response: Data(#"{"data":[{"url":"https://images.example/result.png"}]}"#.utf8)
        )
        let generator = OpenAICompatibleImageGenerator(
            requestPerformer: URLPerformer,
            downloader: downloader
        )

        let result = try await generator.generateImage(
            configuration: imageConfiguration(capability: .imageGeneration, model: "image-model"),
            prompt: "星空"
        )
        XCTAssertEqual(result.data, png)
        let requestedURL = await downloader.requestedURL()
        XCTAssertEqual(requestedURL?.absoluteString, "https://images.example/result.png")

        let invalid = OpenAICompatibleImageGenerator(
            requestPerformer: ImageRequestPerformer(
                response: Data(#"{"data":[{"b64_json":"bm90LWFuLWltYWdl"}]}"#.utf8)
            ),
            downloader: downloader
        )
        do {
            _ = try await invalid.generateImage(
                configuration: imageConfiguration(capability: .imageGeneration, model: "image-model"),
                prompt: "无效图"
            )
            XCTFail("Expected invalid image bytes to fail")
        } catch {
            XCTAssertEqual(error as? ModelServiceError, .invalidResponse)
        }
    }
}

final class ChatImageServiceTests: XCTestCase {
    func testPreparationValidatesImageAndCreatesJPEGThumbnail() async throws {
        let fixture = try ImageStoreFixture.make()
        defer { fixture.cleanup() }
        let service = ChatImageService(mediaStore: fixture.store)
        let png = try XCTUnwrap(imageFeaturePNG())

        let pending = try service.prepare(png)
        let stored = try await service.store(pending)

        XCTAssertEqual(pending.originalData, png)
        XCTAssertFalse(pending.thumbnailData.isEmpty)
        XCTAssertEqual(pending.mimeType, "image/png")
        let originalData = try await service.data(relativePath: stored.original.relativePath)
        let thumbnailData = try await service.data(relativePath: stored.thumbnail.relativePath)
        XCTAssertEqual(originalData, png)
        XCTAssertFalse(thumbnailData.isEmpty)
    }

    func testPreparationRejectsInvalidAndOversizedPayloads() throws {
        let fixture = try ImageStoreFixture.make()
        defer { fixture.cleanup() }
        let service = ChatImageService(mediaStore: fixture.store)

        XCTAssertThrowsError(try service.prepare(Data("not-an-image".utf8)))
        XCTAssertThrowsError(try service.prepare(Data(count: 20 * 1_024 * 1_024 + 1)))
    }

    func testStagedDeletionCanRollbackOrCommit() async throws {
        let fixture = try ImageStoreFixture.make()
        defer { fixture.cleanup() }
        let stored = try await fixture.store.save(
            Data("recoverable".utf8),
            kind: .image,
            fileExtension: "png"
        )

        let rollback = try await fixture.store.stageDeletion(relativePaths: [stored.relativePath])
        let dataDuringStaging = try await fixture.store.data(for: stored.relativePath)
        XCTAssertEqual(dataDuringStaging, Data("recoverable".utf8))
        try await fixture.store.rollbackDeletion(rollback)
        let pendingTransactions = try await fixture.store.pendingDeletionTransactions()
        XCTAssertEqual(pendingTransactions, [])

        let commit = try await fixture.store.stageDeletion(relativePaths: [stored.relativePath])
        try await fixture.store.commitDeletion(commit)
        await assertImageMissing(stored.relativePath, store: fixture.store)
    }
}

@MainActor
final class ImageMessageFlowTests: XCTestCase {
    func testLiveProviderGeneratesImageFromChatAndPersistsAttachment() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let baseURL = environment["EVERLY_LIVE_TEST_IMAGE_URL"],
              let modelName = environment["EVERLY_LIVE_TEST_IMAGE_MODEL"] else {
            throw XCTSkip("Configure the opt-in loopback image provider.")
        }
        guard URLComponents(string: baseURL)?.host == "127.0.0.1" else {
            return XCTFail("The live test must target an isolated loopback provider.")
        }
        let fixture = try makeFixture(
            chatClient: RecordingImageChatClient(reply: "unused"),
            imageGenerator: BoundedImageGenerator(client: OpenAICompatibleImageGenerator())
        )
        defer { fixture.cleanup() }
        let conversationID = try seedConversation(fixture)
        try fixture.dependencies.modelConfigurationRepository.save(ModelServiceConfiguration(
            capability: .imageGeneration, baseURL: baseURL, apiKey: "", modelName: modelName,
            isEnabled: true, followsChatConfiguration: false, updatedAt: .now
        ))
        try await fixture.viewModel.sendMessage(
            "A watercolor of a red lighthouse on a rocky coast",
            images: [],
            forceImageGeneration: true,
            conversationID: conversationID,
            user: imageFeatureUser
        )
        let deadline = ContinuousClock.now + .seconds(100)
        while fixture.viewModel.isGenerating(conversationID: conversationID), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertFalse(fixture.viewModel.isGenerating(conversationID: conversationID))
        XCTAssertNil(fixture.viewModel.generationError(conversationID: conversationID))
        let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
        let generated = messages.filter { $0.role == .assistant && $0.errorCode == MessagesFeatureViewModel.generatedImageMessageCode }
        XCTAssertEqual(generated.count, 1)
        let message = try XCTUnwrap(generated.first)
        XCTAssertEqual(message.attachmentIDs.count, 1)
        let attachment = try XCTUnwrap(fixture.dependencies.attachmentRepository.attachment(
            id: try XCTUnwrap(message.attachmentIDs.first)
        ))
        XCTAssertEqual(attachment.messageID, message.id)
        let data = try await fixture.dependencies.mediaStore.data(for: attachment.relativePath)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertGreaterThan(image.width, 1)
        XCTAssertGreaterThan(image.height, 1)
    }

    func testImageMessageUsesVisionConfigurationAndPersistsAttachment() async throws {
        let chatClient = RecordingImageChatClient(reply: "我看到了")
        let fixture = try makeFixture(chatClient: chatClient)
        defer { fixture.cleanup() }
        let conversationID = try seedConversation(fixture)
        try fixture.dependencies.modelConfigurationRepository.save(
            imageConfiguration(capability: .vision, model: "vision-model")
        )
        let image = try fixture.viewModel.prepareImage(try XCTUnwrap(imageFeaturePNG()))

        try await fixture.viewModel.sendMessage(
            "这是什么？",
            images: [image],
            forceImageGeneration: false,
            conversationID: conversationID,
            user: imageFeatureUser
        )
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }

        let request = try XCTUnwrap(chatClient.requests.last)
        XCTAssertEqual(request.modelName, "vision-model")
        XCTAssertEqual(request.messages.last?.images.count, 1)
        XCTAssertEqual(request.messages.last?.content, "这是什么？")
        let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
        XCTAssertEqual(messages.first?.attachmentIDs.count, 1)
        XCTAssertEqual(try fixture.dependencies.attachmentRepository.fetchAttachments().count, 1)
        XCTAssertEqual(messages.last?.text, "我看到了")
    }

    func testVisionFollowsChatAndMissingVisionFailsWithoutLosingUserImage() async throws {
        let chatClient = RecordingImageChatClient(reply: "跟随成功")
        let fixture = try makeFixture(chatClient: chatClient)
        defer { fixture.cleanup() }
        let conversationID = try seedConversation(fixture)
        let image = try fixture.viewModel.prepareImage(try XCTUnwrap(imageFeaturePNG()))

        try await fixture.viewModel.sendMessage(
            "看图",
            images: [image],
            forceImageGeneration: false,
            conversationID: conversationID,
            user: imageFeatureUser
        )
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }
        XCTAssertEqual(chatClient.requests.last?.modelName, "chat-model")

        var disabledVision = imageConfiguration(capability: .vision, model: "", enabled: false)
        disabledVision.followsChatConfiguration = true
        try fixture.dependencies.modelConfigurationRepository.save(disabledVision)
        try await fixture.viewModel.sendMessage(
            "再看一张",
            images: [image],
            forceImageGeneration: false,
            conversationID: conversationID,
            user: imageFeatureUser
        )
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }

        XCTAssertEqual(
            fixture.viewModel.generationError(conversationID: conversationID),
            ModelServiceError.capabilityNotConfigured.localizedDescription
        )
        let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
        XCTAssertTrue(messages.contains { $0.role == .user && $0.text == "再看一张" && !$0.attachmentIDs.isEmpty })
    }

    func testNaturalLanguageAndExplicitImageGenerationPersistGeneratedImage() async throws {
        let png = try XCTUnwrap(imageFeaturePNG())
        let generator = RecordingImageGenerator(result: .success(GeneratedImagePayload(data: png, mimeType: "image/png")))
        let fixture = try makeFixture(
            chatClient: RecordingImageChatClient(reply: "unused"),
            imageGenerator: generator
        )
        defer { fixture.cleanup() }
        let conversationID = try seedConversation(fixture)
        try fixture.dependencies.modelConfigurationRepository.save(
            imageConfiguration(capability: .imageGeneration, model: "image-model")
        )

        try await fixture.viewModel.sendMessage(
            "请生成一张图片：雨夜街道",
            images: [],
            forceImageGeneration: false,
            conversationID: conversationID,
            user: imageFeatureUser
        )
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }
        try await fixture.viewModel.sendMessage(
            "山间小屋",
            images: [],
            forceImageGeneration: true,
            conversationID: conversationID,
            user: imageFeatureUser
        )
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }

        let prompts = await generator.prompts()
        XCTAssertEqual(prompts, ["请生成一张图片：雨夜街道", "山间小屋"])
        let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
        let generated = messages.filter { $0.errorCode == MessagesFeatureViewModel.generatedImageMessageCode }
        XCTAssertEqual(generated.count, 2)
        XCTAssertTrue(generated.allSatisfy { $0.attachmentIDs.count == 1 })
    }

    func testMissingImageModelIsReportedAndGenerationCancellationCreatesNoAssistantImage() async throws {
        let suspendedGenerator = RecordingImageGenerator(result: .suspended)
        let fixture = try makeFixture(
            chatClient: RecordingImageChatClient(reply: "unused"),
            imageGenerator: suspendedGenerator
        )
        defer { fixture.cleanup() }
        let conversationID = try seedConversation(fixture)

        try await fixture.viewModel.sendMessage(
            "生成图片：海边",
            images: [],
            forceImageGeneration: true,
            conversationID: conversationID,
            user: imageFeatureUser
        )
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }
        XCTAssertEqual(
            fixture.viewModel.generationError(conversationID: conversationID),
            ModelServiceError.capabilityNotConfigured.localizedDescription
        )

        try fixture.dependencies.modelConfigurationRepository.save(
            imageConfiguration(capability: .imageGeneration, model: "image-model")
        )
        try await fixture.viewModel.sendMessage(
            "生成图片：森林",
            images: [],
            forceImageGeneration: true,
            conversationID: conversationID,
            user: imageFeatureUser
        )
        await waitUntilAsync {
            await suspendedGenerator.prompts().contains("生成图片：森林")
        }
        fixture.viewModel.stopGeneration(conversationID: conversationID)
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }
        await waitUntilAsync {
            await suspendedGenerator.cancellationCount() > 0
        }
        let cancellationCount = await suspendedGenerator.cancellationCount()
        XCTAssertGreaterThan(cancellationCount, 0)
        let messages = try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
        XCTAssertFalse(messages.contains { $0.role == .assistant && !$0.attachmentIDs.isEmpty })
    }

    func testOversizedGeneratedImageIsRejectedWithoutAssistantAttachment() async throws {
        let generator = RecordingImageGenerator(result: .success(GeneratedImagePayload(
            data: Data(count: 20 * 1_024 * 1_024 + 1),
            mimeType: "image/png"
        )))
        let fixture = try makeFixture(
            chatClient: RecordingImageChatClient(reply: "unused"),
            imageGenerator: generator
        )
        defer { fixture.cleanup() }
        let conversationID = try seedConversation(fixture)
        try fixture.dependencies.modelConfigurationRepository.save(
            imageConfiguration(capability: .imageGeneration, model: "image-model")
        )

        try await fixture.viewModel.sendMessage(
            "生成图片：超大测试",
            images: [],
            forceImageGeneration: true,
            conversationID: conversationID,
            user: imageFeatureUser
        )
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }

        XCTAssertEqual(
            fixture.viewModel.generationError(conversationID: conversationID),
            AppLocalization.string("图片过大，请选择 20 MB 以内的图片。")
        )
        let messages = try fixture.dependencies.conversationRepository.fetchMessages(
            conversationID: conversationID
        )
        XCTAssertFalse(messages.contains { $0.role == .assistant && !$0.attachmentIDs.isEmpty })
        XCTAssertEqual(try fixture.dependencies.attachmentRepository.fetchAttachments(), [])
    }

    func testMediaMessagePersistenceFailureCleansFilesAndLeavesNoRecords() async throws {
        let fixture = try makeFixture(chatClient: RecordingImageChatClient(reply: "unused"))
        defer { fixture.cleanup() }
        let conversationID = try seedConversation(fixture)
        let failingViewModel = makeViewModel(
            fixture: fixture,
            chatClient: RecordingImageChatClient(reply: "unused"),
            imageGenerator: RecordingImageGenerator(result: .failure(.invalidResponse)),
            deletionRepository: fixture.dependencies.chatContentDeletionRepository,
            mediaMessageRepository: FailingChatMediaMessageRepository()
        )
        failingViewModel.load()
        let image = try failingViewModel.prepareImage(try XCTUnwrap(imageFeaturePNG()))

        do {
            try await failingViewModel.sendMessage(
                "不应落库",
                images: [image],
                forceImageGeneration: false,
                conversationID: conversationID,
                user: imageFeatureUser
            )
            XCTFail("Expected media message persistence failure")
        } catch {
            XCTAssertEqual(error as? EverlyError, .persistenceFailed)
        }

        let messages = try fixture.dependencies.conversationRepository.fetchMessages(
            conversationID: conversationID
        )
        let imageUsage = try await fixture.dependencies.mediaStore.storageUsage(kind: .image)
        XCTAssertEqual(messages, [])
        XCTAssertEqual(try fixture.dependencies.attachmentRepository.fetchAttachments(), [])
        XCTAssertEqual(imageUsage, 0)
    }

    func testMessageDeletionRemovesMediaAndPersistenceFailureLeavesEverythingReadable() async throws {
        let fixture = try makeFixture(chatClient: RecordingImageChatClient(reply: "reply"))
        defer { fixture.cleanup() }
        let conversationID = try seedConversation(fixture)
        let first = try fixture.viewModel.prepareImage(try XCTUnwrap(imageFeaturePNG()))
        try await fixture.viewModel.sendMessage(
            "删除测试",
            images: [first],
            forceImageGeneration: false,
            conversationID: conversationID,
            user: imageFeatureUser
        )
        await waitUntil { !fixture.viewModel.isGenerating(conversationID: conversationID) }
        let message = try XCTUnwrap(
            try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
                .first(where: { $0.role == .user })
        )
        let attachment = try XCTUnwrap(
            try fixture.dependencies.attachmentRepository.attachment(id: try XCTUnwrap(message.attachmentIDs.first))
        )

        try await fixture.viewModel.deleteMessage(messageID: message.id, conversationID: conversationID)
        XCTAssertNil(try fixture.dependencies.attachmentRepository.attachment(id: attachment.id))
        await assertImageMissing(attachment.relativePath, store: fixture.dependencies.mediaStore)

        let failingRepository = FailingChatContentDeletionRepository(
            wrapped: fixture.dependencies.chatContentDeletionRepository
        )
        let failingViewModel = makeViewModel(
            fixture: fixture,
            chatClient: RecordingImageChatClient(reply: "reply"),
            imageGenerator: RecordingImageGenerator(result: .failure(.invalidResponse)),
            deletionRepository: failingRepository
        )
        failingViewModel.load()
        let second = try failingViewModel.prepareImage(try XCTUnwrap(imageFeaturePNG()))
        try await failingViewModel.sendMessage(
            "回滚测试",
            images: [second],
            forceImageGeneration: false,
            conversationID: conversationID,
            user: imageFeatureUser
        )
        await waitUntil { !failingViewModel.isGenerating(conversationID: conversationID) }
        let rollbackMessage = try XCTUnwrap(
            try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversationID)
                .first(where: { $0.text == "回滚测试" })
        )
        let rollbackAttachment = try XCTUnwrap(
            try fixture.dependencies.attachmentRepository.attachment(
                id: try XCTUnwrap(rollbackMessage.attachmentIDs.first)
            )
        )

        do {
            try await failingViewModel.deleteMessage(
                messageID: rollbackMessage.id,
                conversationID: conversationID
            )
            XCTFail("Expected persistence failure")
        } catch {
            XCTAssertEqual(error as? EverlyError, .persistenceFailed)
        }
        XCTAssertNotNil(try fixture.dependencies.attachmentRepository.attachment(id: rollbackAttachment.id))
        let rollbackData = try await fixture.dependencies.mediaStore.data(
            for: rollbackAttachment.relativePath
        )
        let pendingTransactions = try await fixture.dependencies.mediaStore.pendingDeletionTransactions()
        XCTAssertEqual(rollbackData, second.originalData)
        XCTAssertEqual(pendingTransactions, [])
    }

    private func makeFixture(
        chatClient: RecordingImageChatClient,
        imageGenerator: any ImageGenerating = RecordingImageGenerator(
            result: .failure(.invalidResponse)
        )
    ) throws -> ImageMessageFixture {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyImageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let dependencies = try AppDependencies.inMemory(
            applicationSupportURL: rootURL,
            chatCompletion: chatClient,
            imageGenerator: imageGenerator
        )
        let fixture = ImageMessageFixture(
            dependencies: dependencies,
            viewModel: MessagesFeatureViewModel(
                conversationRepository: dependencies.conversationRepository,
                attachmentRepository: dependencies.attachmentRepository,
                chatContentDeletionRepository: dependencies.chatContentDeletionRepository,
                chatMediaMessageRepository: dependencies.chatMediaMessageRepository,
                characterRepository: dependencies.characterRepository,
                memoryRepository: dependencies.memoryRepository,
                confirmedRelationships: dependencies.confirmedRelationshipRepository,
                profileRepository: dependencies.profileRepository,
                modelConfigurationRepository: dependencies.modelConfigurationRepository,
                chatClient: chatClient,
                imageGenerator: imageGenerator,
                imageService: dependencies.chatImageService,
                insightMaintainer: ImageInsightMaintainerStub()
            ),
            rootURL: rootURL
        )
        return fixture
    }

    private func makeViewModel(
        fixture: ImageMessageFixture,
        chatClient: RecordingImageChatClient,
        imageGenerator: RecordingImageGenerator,
        deletionRepository: any ChatContentDeletionRepository,
        mediaMessageRepository: (any ChatMediaMessageRepository)? = nil
    ) -> MessagesFeatureViewModel {
        MessagesFeatureViewModel(
            conversationRepository: fixture.dependencies.conversationRepository,
            attachmentRepository: fixture.dependencies.attachmentRepository,
            chatContentDeletionRepository: deletionRepository,
            chatMediaMessageRepository: mediaMessageRepository
                ?? fixture.dependencies.chatMediaMessageRepository,
            characterRepository: fixture.dependencies.characterRepository,
            memoryRepository: fixture.dependencies.memoryRepository,
            confirmedRelationships: fixture.dependencies.confirmedRelationshipRepository,
            profileRepository: fixture.dependencies.profileRepository,
            modelConfigurationRepository: fixture.dependencies.modelConfigurationRepository,
            chatClient: chatClient,
            imageGenerator: imageGenerator,
            imageService: fixture.dependencies.chatImageService,
            insightMaintainer: ImageInsightMaintainerStub()
        )
    }

    private func seedConversation(_ fixture: ImageMessageFixture) throws -> String {
        let character = imageFeatureCharacter
        try fixture.dependencies.characterRepository.save(character)
        try fixture.dependencies.modelConfigurationRepository.save(
            imageConfiguration(capability: .chat, model: "chat-model")
        )
        fixture.viewModel.load()
        return try fixture.viewModel.openOrCreateDirectConversation(person: PersonSummary(
            id: character.id,
            name: character.name,
            shortName: "图",
            status: character.status,
            relationship: "初识",
            note: character.persona,
            avatarStyle: .blue,
            isOnline: true
        ))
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

    private func waitUntilAsync(
        timeout: TimeInterval = 2,
        condition: @escaping () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        var didSatisfy = await condition()
        while !didSatisfy, Date() < deadline {
            await Task.yield()
            didSatisfy = await condition()
        }
        XCTAssertTrue(didSatisfy)
    }
}

private actor ImageRequestPerformer: OpenAIRequestPerforming {
    private let response: Data
    private var request: OpenAIAPIRequest?

    init(response: Data) {
        self.response = response
    }

    func discoverModels(baseURL: String, apiKey: String) async throws -> [DiscoveredModel] { [] }

    func perform(
        _ request: OpenAIAPIRequest,
        baseURL: String,
        apiKey: String
    ) async throws -> Data {
        self.request = request
        return response
    }

    func capturedRequest() -> OpenAIAPIRequest? { request }
}

private actor ImageDownloaderStub: GeneratedImageDownloading {
    private let payload: GeneratedImagePayload
    private var url: URL?

    init(payload: GeneratedImagePayload) {
        self.payload = payload
    }

    func download(from url: URL) async throws -> GeneratedImagePayload {
        self.url = url
        return payload
    }

    func requestedURL() -> URL? { url }
}

private struct ImageFeatureSSETransport: ServerSentEventHTTPTransporting {
    let statusCode: Int
    let lines: [String]

    func stream(_ request: URLRequest) async throws -> ServerSentEventHTTPResponse {
        ServerSentEventHTTPResponse(
            statusCode: statusCode,
            lines: AsyncThrowingStream { continuation in
                for line in lines {
                    continuation.yield(line)
                }
                continuation.finish()
            }
        )
    }
}

private final class RecordingImageChatClient: ChatCompletionStreaming, @unchecked Sendable {
    struct Request {
        let modelName: String
        let messages: [ChatCompletionMessage]
    }

    private let lock = NSLock()
    private let reply: String
    private var storedRequests: [Request] = []

    init(reply: String) {
        self.reply = reply
    }

    var requests: [Request] {
        lock.lock()
        defer { lock.unlock() }
        return storedRequests
    }

    func streamCompletion(
        configuration: ModelServiceConfiguration,
        messages: [ChatCompletionMessage]
    ) -> AsyncThrowingStream<String, Error> {
        lock.lock()
        storedRequests.append(Request(modelName: configuration.modelName, messages: messages))
        lock.unlock()
        return AsyncThrowingStream { continuation in
            continuation.yield(reply)
            continuation.finish()
        }
    }
}

private actor RecordingImageGenerator: ImageGenerating {
    enum Result {
        case success(GeneratedImagePayload)
        case failure(ModelServiceError)
        case suspended
    }

    private let result: Result
    private var storedPrompts: [String] = []
    private var storedCancellationCount = 0

    init(result: Result) {
        self.result = result
    }

    func generateImage(
        configuration: ModelServiceConfiguration,
        prompt: String
    ) async throws -> GeneratedImagePayload {
        storedPrompts.append(prompt)
        switch result {
        case .success(let payload):
            return payload
        case .failure(let error):
            throw error
        case .suspended:
            do {
                try await Task.sleep(for: .seconds(30))
                throw ModelServiceError.timedOut
            } catch is CancellationError {
                storedCancellationCount += 1
                throw CancellationError()
            }
        }
    }

    func prompts() -> [String] { storedPrompts }
    func cancellationCount() -> Int { storedCancellationCount }
}

@MainActor
private final class FailingChatContentDeletionRepository: ChatContentDeletionRepository {
    private let wrapped: any ChatContentDeletionRepository

    init(wrapped: any ChatContentDeletionRepository) {
        self.wrapped = wrapped
    }

    func makePlan(scope: ChatContentDeletionScope) throws -> ChatContentDeletionPlan {
        try wrapped.makePlan(scope: scope)
    }

    func apply(_ plan: ChatContentDeletionPlan, updating message: EverlyMessage?) throws {
        throw EverlyError.persistenceFailed
    }
}

@MainActor
private final class FailingChatMediaMessageRepository: ChatMediaMessageRepository {
    func save(
        message: EverlyMessage,
        attachments: [EverlyAttachment],
        marksRead: Bool
    ) throws -> EverlyConversation {
        throw EverlyError.persistenceFailed
    }

    func save(
        event: ChatEvent, message: EverlyMessage, attachments: [EverlyAttachment],
        expectedConversation: EverlyConversation
    ) throws -> EverlyConversation {
        throw EverlyError.persistenceFailed
    }

    func append(attachment: EverlyAttachment, to messageID: String) throws -> EverlyMessage {
        throw EverlyError.persistenceFailed
    }
}

@MainActor
private final class ImageInsightMaintainerStub: ConversationInsightMaintaining {
    func process(conversationID: String, characterID: String) async throws -> Bool { false }
}

private struct ImageMessageFixture {
    let dependencies: AppDependencies
    let viewModel: MessagesFeatureViewModel
    let rootURL: URL

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

private struct ImageStoreFixture {
    let store: LocalMediaStore
    let rootURL: URL

    static func make() throws -> ImageStoreFixture {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyChatImageServiceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        return ImageStoreFixture(
            store: try LocalMediaStore(applicationSupportURL: rootURL),
            rootURL: rootURL
        )
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

private let imageFeatureUser = PersonSummary(
    id: EverlyUserProfile.currentUserID,
    name: "我",
    shortName: "我",
    status: "",
    relationship: "",
    note: "",
    avatarStyle: .graphite,
    isOnline: true
)

private let imageFeatureCharacter = EverlyCharacter(
    id: "image-character",
    name: "图片角色",
    avatarPath: nil,
    status: "在线",
    persona: "自然回应图片",
    scenario: "日常聊天",
    firstMessage: "",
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
    updatedAt: .now
)

private func imageConfiguration(
    capability: ModelCapability,
    model: String,
    enabled: Bool = true
) -> ModelServiceConfiguration {
    ModelServiceConfiguration(
        capability: capability,
        baseURL: "https://example.com/v1",
        apiKey: "",
        modelName: model,
        isEnabled: enabled,
        followsChatConfiguration: false,
        updatedAt: .now
    )
}

private func imageFeaturePNG() -> Data? {
    Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
}

private func assertImageMissing(
    _ relativePath: String,
    store: any MediaStoring,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await store.data(for: relativePath)
        XCTFail("Expected image to be deleted", file: file, line: line)
    } catch {
        XCTAssertEqual(error as? EverlyError, .mediaFileMissing, file: file, line: line)
    }
}
