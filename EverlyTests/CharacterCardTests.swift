import Foundation
import XCTest
@testable import Everly

final class CharacterCardCodecTests: XCTestCase {
    func testV2JSONRoundTripPreservesCoreLorebookAndExtensionFields() throws {
        let original = try makeCharacterCardJSON(name: "林晚", includesPreservedFields: true)
        let codec = CharacterCardCodec()

        let decoded = try codec.decode(original)

        XCTAssertEqual(decoded.name, "林晚")
        XCTAssertEqual(decoded.persona, "安静而敏锐")
        XCTAssertEqual(decoded.status, "慢热")
        XCTAssertEqual(decoded.alternateGreetings, ["早上好", "又见面了"])
        XCTAssertEqual(jsonDictionary(decoded.lorebookJSON)?["name"] as? String, "城市旧书店")
        XCTAssertEqual(jsonDictionary(decoded.extensionsJSON)?["depth_prompt"] as? String, "保持自然")

        let exported = try codec.encode(makeCharacter(from: decoded))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: exported) as? [String: Any])
        let data = try XCTUnwrap(root["data"] as? [String: Any])
        XCTAssertEqual(root["spec"] as? String, "chara_card_v2")
        XCTAssertEqual(data["creator_notes"] as? String, "测试创建者说明")
        XCTAssertEqual(data["post_history_instructions"] as? String, "保持连贯")
        XCTAssertEqual(data["tags"] as? [String], ["日常", "朋友"])
        XCTAssertEqual((data["extensions"] as? [String: Any])?["depth_prompt"] as? String, "保持自然")
    }

    func testPNGTextChunkDecodesCardAndKeepsAvatarBytes() throws {
        let json = try makeCharacterCardJSON(name: "PNG 角色", includesPreservedFields: false)
        let png = makePNG(cardJSON: json)

        let card = try CharacterCardCodec().decode(png)

        XCTAssertEqual(card.name, "PNG 角色")
        XCTAssertEqual(card.avatarData, png)
    }

    func testPNGInternationalTextChunkDecodesUncompressedMetadata() throws {
        let json = try makeCharacterCardJSON(name: "iTXt 角色", includesPreservedFields: false)
        let png = makePNGWithInternationalText(cardJSON: json)

        let card = try CharacterCardCodec().decode(png)

        XCTAssertEqual(card.name, "iTXt 角色")
        XCTAssertEqual(card.avatarData, png)
    }

    func testInvalidCardsReturnSpecificErrors() throws {
        let codec = CharacterCardCodec()

        XCTAssertThrowsError(try codec.decode(Data("not-json".utf8))) { error in
            XCTAssertEqual(error as? CharacterCardError, .invalidJSON)
        }

        let unsupported = try JSONSerialization.data(withJSONObject: ["name": "旧卡"])
        XCTAssertThrowsError(try codec.decode(unsupported)) { error in
            XCTAssertEqual(error as? CharacterCardError, .unsupportedSpecification)
        }

        let pngWithoutMetadata = makePNG(cardJSON: nil)
        XCTAssertThrowsError(try codec.decode(pngWithoutMetadata)) { error in
            XCTAssertEqual(error as? CharacterCardError, .missingPNGMetadata)
        }
    }

    fileprivate func makePNG(cardJSON: Data?) -> Data {
        var data = Data([137, 80, 78, 71, 13, 10, 26, 10])
        if let cardJSON {
            var text = Data("chara".utf8)
            text.append(0)
            text.append(Data(cardJSON.base64EncodedString().utf8))
            data.append(chunk(type: "tEXt", content: text))
        }
        data.append(chunk(type: "IEND", content: Data()))
        return data
    }

    private func makePNGWithInternationalText(cardJSON: Data) -> Data {
        var data = Data([137, 80, 78, 71, 13, 10, 26, 10])
        var text = Data("chara".utf8)
        text.append(contentsOf: [0, 0, 0, 0, 0])
        text.append(Data(cardJSON.base64EncodedString().utf8))
        data.append(chunk(type: "iTXt", content: text))
        data.append(chunk(type: "IEND", content: Data()))
        return data
    }

    private func chunk(type: String, content: Data) -> Data {
        var chunk = bigEndianData(content.count)
        chunk.append(Data(type.utf8))
        chunk.append(content)
        chunk.append(Data([0, 0, 0, 0]))
        return chunk
    }

    private func bigEndianData(_ value: Int) -> Data {
        let unsigned = UInt32(clamping: value)
        return Data([
            UInt8((unsigned >> 24) & 0xff),
            UInt8((unsigned >> 16) & 0xff),
            UInt8((unsigned >> 8) & 0xff),
            UInt8(unsigned & 0xff)
        ])
    }

    private func makeCharacter(from card: ParsedCharacterCard) -> EverlyCharacter {
        EverlyCharacter(
            id: "character-1",
            name: card.name,
            avatarPath: nil,
            status: card.status,
            persona: card.persona,
            scenario: card.scenario,
            firstMessage: card.firstMessage,
            exampleDialogue: card.exampleDialogue,
            systemPrompt: card.systemPrompt,
            lorebookJSON: card.lorebookJSON,
            alternateGreetings: card.alternateGreetings,
            extensionsJSON: card.extensionsJSON,
            avatarStyle: AvatarStyle.rose.rawValue,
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
    }

    private func jsonDictionary(_ data: Data?) -> [String: Any]? {
        guard let data else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

final class CharacterCardImporterTests: XCTestCase {
    func testLocalImportAcceptsDirectJSONFile() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyLocalCardTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let fileURL = rootURL.appendingPathComponent("character.json")
        let json = try makeCharacterCardJSON(name: "本地角色", includesPreservedFields: false)
        try json.write(to: fileURL, options: .atomic)

        let importer = CharacterCardImporter()
        let card = try await importer.importLocalFile(at: fileURL)

        XCTAssertEqual(card.name, "本地角色")
    }

    func testRemoteImportAcceptsDirectJSONAndRejectsUnsafeOrSharePageResponses() async throws {
        let json = try makeCharacterCardJSON(
            name: "远程角色",
            includesPreservedFields: false
        )
        let fetcher = StubCharacterCardRemoteFetcher(response: RemoteCharacterCardResponse(
            data: json,
            statusCode: 200,
            contentType: "application/json; charset=utf-8",
            finalURL: URL(string: "https://example.com/character.json")
        ))
        let importer = CharacterCardImporter(remoteFetcher: fetcher)

        do {
            _ = try await importer.importRemoteFile(from: "not a URL")
            XCTFail("Expected malformed URL to be rejected")
        } catch {
            XCTAssertEqual(error as? CharacterCardError, .invalidURL)
        }

        let card = try await importer.importRemoteFile(from: "https://example.com/character.json")
        XCTAssertEqual(card.name, "远程角色")

        do {
            _ = try await importer.importRemoteFile(from: "http://example.com/character.json")
            XCTFail("Expected public HTTP to be rejected")
        } catch {
            XCTAssertEqual(error as? CharacterCardError, .insecurePublicHTTP)
        }

        await fetcher.setResponse(RemoteCharacterCardResponse(
            data: Data("<html>share page</html>".utf8),
            statusCode: 200,
            contentType: "text/html",
            finalURL: URL(string: "https://example.com/share/1")
        ))
        do {
            _ = try await importer.importRemoteFile(from: "https://example.com/share/1")
            XCTFail("Expected HTML to be rejected")
        } catch {
            XCTAssertEqual(error as? CharacterCardError, .unsupportedContentType)
        }
    }

    func testRemoteImportReportsHTTPStatusAndLocalHTTPIsAllowed() async throws {
        let fetcher = StubCharacterCardRemoteFetcher(response: RemoteCharacterCardResponse(
            data: Data(),
            statusCode: 404,
            contentType: "application/json",
            finalURL: URL(string: "http://127.0.0.1/card.json")
        ))
        let importer = CharacterCardImporter(remoteFetcher: fetcher)

        do {
            _ = try await importer.importRemoteFile(from: "http://127.0.0.1/card.json")
            XCTFail("Expected HTTP status failure")
        } catch {
            XCTAssertEqual(error as? CharacterCardError, .invalidHTTPStatus(404))
        }
    }
}

@MainActor
final class CharacterManagementTests: XCTestCase {
    func testLiveProviderRevisesDraftBeforeUserConfirmsCreation() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let baseURL = environment["EVERLY_LIVE_TEST_BASE_URL"],
              let modelName = environment["EVERLY_LIVE_TEST_MODEL"] else {
            throw XCTSkip("Configure the opt-in loopback chat provider.")
        }
        guard URLComponents(string: baseURL)?.host == "127.0.0.1" else {
            return XCTFail("The live test must target an isolated loopback provider.")
        }
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        try dependencies.modelConfigurationRepository.save(ModelServiceConfiguration(
            capability: .chat, baseURL: baseURL, apiKey: "", modelName: modelName,
            isEnabled: true, followsChatConfiguration: false, updatedAt: .now
        ))
        let assistant = CharacterDraftAssistant(
            configurations: dependencies.modelConfigurationRepository,
            client: BoundedChatCompletion(client: OpenAICompatibleChatClient())
        )
        var input = CharacterEditorDraft()
        input.ttsVoice = "fixture-voice"
        let suggested = try await assistant.suggest(
            description: "Create an adult fictional character named Iris, age 34, whose occupation is potter.",
            revising: input
        )
        XCTAssertEqual(suggested.name, "Iris")
        XCTAssertTrue(suggested.identity.occupation.localizedCaseInsensitiveContains("potter"))
        let revised = try await assistant.suggest(
            description: "Change the occupation to botanist. Keep the name and age unchanged.",
            revising: suggested
        )
        XCTAssertTrue(revised.identity.occupation.localizedCaseInsensitiveContains("botanist"))
        XCTAssertEqual(revised.name, "Iris")
        XCTAssertEqual(revised.ageText, "34")
        XCTAssertEqual(revised.ttsVoice, input.ttsVoice)
        XCTAssertTrue(try dependencies.characterRepository.fetchCharacters(includeArchived: true).isEmpty)
        let saved = try await dependencies.characterLifecycleService.create(revised, source: .assisted)
        XCTAssertEqual(try dependencies.characterRepository.character(id: saved.id), saved)
        XCTAssertEqual(saved.identity?.age, 34)
    }

    func testDuplicateImportWaitsForConfirmationAndCreatesIndependentCopy() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let existing = makeCharacter(id: "existing", name: "同名角色")
        try fixture.dependencies.characterRepository.save(existing)

        let importedCard = ParsedCharacterCard(
            name: existing.name,
            status: "新状态",
            persona: "新描述",
            scenario: "",
            firstMessage: "你好",
            exampleDialogue: "",
            systemPrompt: "",
            lorebookJSON: nil,
            alternateGreetings: [],
            extensionsJSON: nil,
            avatarData: nil
        )
        let importer = StubCharacterCardImporter(card: importedCard)
        let viewModel = CharacterManagementViewModel(
            characterRepository: fixture.dependencies.characterRepository,
            lifecycleService: fixture.dependencies.characterLifecycleService,
            importer: importer
        )
        viewModel.load()

        await viewModel.importRemoteFile(from: "https://example.com/card.json")
        XCTAssertEqual(try fixture.dependencies.characterRepository.fetchCharacters(includeArchived: true), [existing])
        var importedDraft = try XCTUnwrap(viewModel.takeImportedDraft())
        XCTAssertNotEqual(importedDraft.name, existing.name)
        importedDraft.name = "已调整的副本"
        importedDraft.ageText = "28"
        let createdID = await viewModel.create(importedDraft, source: .characterCard)
        let copyID = try XCTUnwrap(createdID)
        XCTAssertNotEqual(copyID, existing.id)
        XCTAssertEqual(try fixture.dependencies.characterRepository.character(id: copyID)?.name, importedDraft.name)
        XCTAssertEqual(try fixture.dependencies.characterRepository.lock(characterID: copyID)?.source, .characterCard)
        XCTAssertEqual(try fixture.dependencies.characterRepository.character(id: existing.id), existing)
    }

    func testLifecycleValidatesJSONFieldsAndPersistsAvatar() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        var draft = CharacterEditorDraft()
        draft.ageText = "28"
        draft.name = "头像角色"
        draft.lorebookJSONText = #"{"entries": []}"#
        draft.extensionsJSONText = #"{"custom": true}"#
        draft.avatarData = try XCTUnwrap(onePixelPNG())

        let character = try await fixture.dependencies.characterLifecycleService.create(draft, source: .manual)
        let avatarPath = try XCTUnwrap(character.avatarPath)

        XCTAssertEqual(try fixture.dependencies.characterRepository.character(id: character.id)?.name, "头像角色")
        let savedAvatarData = try await fixture.dependencies.mediaStore.data(for: avatarPath)
        XCTAssertFalse(savedAvatarData.isEmpty)

        draft.lorebookJSONText = "[]"
        do {
            _ = try await fixture.dependencies.characterLifecycleService.create(draft, source: .manual)
            XCTFail("Expected invalid lorebook shape")
        } catch {
            XCTAssertEqual(error as? CharacterCardError, .invalidLorebook)
        }
    }

    func testCascadeDeletionRemovesRelatedRecordsAndMedia() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var character = makeCharacter(id: "character-delete", name: "待删除")
        let avatar = try await fixture.dependencies.mediaStore.save(
            try XCTUnwrap(onePixelPNG()),
            kind: .image,
            fileExtension: "png"
        )
        character.avatarPath = avatar.relativePath
        try fixture.dependencies.characterRepository.save(character)

        let conversation = EverlyConversation(
            id: "conversation-delete",
            title: character.name,
            kind: .direct,
            participantIDs: [character.id],
            participantOrder: [character.id],
            groupReplyMode: .automatic,
            selectedResponderID: character.id,
            generatesVoiceReplies: false,
            isPinned: false,
            lastReadAt: now,
            createdAt: now,
            updatedAt: now
        )
        try fixture.dependencies.conversationRepository.save(conversation)
        let message = EverlyMessage(
            id: "message-delete",
            conversationID: conversation.id,
            senderID: character.id,
            senderName: character.name,
            role: .assistant,
            text: "测试",
            status: .sent,
            errorCode: nil,
            attachmentIDs: ["attachment-delete"],
            replacesMessageID: nil,
            createdAt: now,
            updatedAt: now
        )
        try fixture.dependencies.conversationRepository.save(message)
        let messageMedia = try await fixture.dependencies.mediaStore.save(
            Data("media".utf8),
            kind: .image,
            fileExtension: "dat"
        )
        try fixture.dependencies.attachmentRepository.save(EverlyAttachment(
            id: "attachment-delete",
            messageID: message.id,
            momentID: nil,
            kind: .image,
            relativePath: messageMedia.relativePath,
            thumbnailRelativePath: nil,
            mimeType: "application/octet-stream",
            transcript: nil,
            byteCount: messageMedia.byteCount,
            createdAt: now
        ))
        try fixture.dependencies.memoryRepository.save(EverlyMemory(
            id: "memory-delete",
            characterID: character.id,
            conversationID: conversation.id,
            kind: .event,
            title: "测试",
            detail: "测试",
            occurredAt: now,
            createdAt: now,
            updatedAt: now
        ))
        try fixture.dependencies.memoryRepository.save(EverlyRelationship(
            id: "relationship-delete",
            characterID: character.id,
            stage: .friend,
            closeness: 20,
            updatedAt: now
        ))
        try fixture.dependencies.memoryRepository.save(EverlyRelationshipGroup(
            id: "group-delete",
            title: "测试",
            characterIDs: [character.id],
            createdAt: now,
            updatedAt: now
        ))
        let momentMedia = try await fixture.dependencies.mediaStore.save(
            Data("moment-media".utf8),
            kind: .image,
            fileExtension: "dat"
        )
        let momentAttachment = EverlyAttachment(
            id: "moment-attachment-delete",
            messageID: nil,
            momentID: "moment-delete",
            kind: .image,
            relativePath: momentMedia.relativePath,
            thumbnailRelativePath: nil,
            mimeType: "application/octet-stream",
            transcript: nil,
            byteCount: momentMedia.byteCount,
            createdAt: now
        )
        let moment = EverlyMoment(
            id: "moment-delete",
            authorID: character.id,
            text: "动态",
            visibility: .everyone,
            city: nil,
            mood: nil,
            imageAttachmentIDs: [momentAttachment.id],
            isGenerated: true,
            createdAt: now,
            updatedAt: now
        )
        try fixture.dependencies.momentMutationRepository.save(
            moment: moment,
            attachments: [momentAttachment]
        )
        try fixture.dependencies.momentRepository.save(EverlyMomentComment(
            id: "comment-delete",
            momentID: moment.id,
            authorID: character.id,
            text: "评论",
            replyingToCommentID: nil,
            replyingToAuthorID: nil,
            createdAt: now
        ))
        try fixture.dependencies.momentRepository.save(EverlyMomentReaction(
            id: "reaction-delete",
            momentID: moment.id,
            actorID: character.id,
            kind: .like,
            createdAt: now
        ))

        try await fixture.dependencies.characterLifecycleService.permanentlyDelete(
            characterID: character.id,
            cascadeRelatedData: true
        )

        XCTAssertNil(try fixture.dependencies.characterRepository.character(id: character.id))
        XCTAssertNil(try fixture.dependencies.conversationRepository.conversation(id: conversation.id))
        XCTAssertEqual(try fixture.dependencies.attachmentRepository.fetchAttachments(), [])
        XCTAssertEqual(try fixture.dependencies.memoryRepository.fetchMemories(characterID: character.id), [])
        XCTAssertNil(try fixture.dependencies.memoryRepository.fetchRelationship(characterID: character.id))
        XCTAssertEqual(try fixture.dependencies.memoryRepository.fetchGroups().first?.characterIDs, [])
        XCTAssertEqual(try fixture.dependencies.momentRepository.fetchMoments(), [])
        await assertMediaMissing(avatar.relativePath, store: fixture.dependencies.mediaStore)
        await assertMediaMissing(messageMedia.relativePath, store: fixture.dependencies.mediaStore)
        await assertMediaMissing(momentMedia.relativePath, store: fixture.dependencies.mediaStore)
    }

    func testDeleteWithoutCascadeKeepsRelatedConversation() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let character = makeCharacter(id: "character-keep", name: "保留历史")
        try fixture.dependencies.characterRepository.save(character)
        let conversation = EverlyConversation(
            id: "conversation-keep",
            title: character.name,
            kind: .direct,
            participantIDs: [character.id],
            participantOrder: [character.id],
            groupReplyMode: .automatic,
            selectedResponderID: character.id,
            generatesVoiceReplies: false,
            isPinned: false,
            lastReadAt: .now,
            createdAt: .now,
            updatedAt: .now
        )
        try fixture.dependencies.conversationRepository.save(conversation)

        try await fixture.dependencies.characterLifecycleService.permanentlyDelete(
            characterID: character.id,
            cascadeRelatedData: false
        )

        XCTAssertNil(try fixture.dependencies.characterRepository.character(id: character.id))
        XCTAssertNotNil(try fixture.dependencies.conversationRepository.conversation(id: conversation.id))
    }

    private func makeFixture() throws -> CharacterManagementFixture {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyCharacterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        return CharacterManagementFixture(
            dependencies: try AppDependencies.inMemory(applicationSupportURL: rootURL),
            rootURL: rootURL
        )
    }

    private func makeCharacter(id: String, name: String) -> EverlyCharacter {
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

    private func onePixelPNG() -> Data? {
        Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
    }

    private func assertMediaMissing(
        _ relativePath: String,
        store: any MediaStoring,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await store.data(for: relativePath)
            XCTFail("Expected media to be deleted", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? EverlyError, .mediaFileMissing, file: file, line: line)
        }
    }
}

private actor StubCharacterCardRemoteFetcher: CharacterCardRemoteFetching {
    private var response: RemoteCharacterCardResponse

    init(response: RemoteCharacterCardResponse) {
        self.response = response
    }

    func setResponse(_ response: RemoteCharacterCardResponse) {
        self.response = response
    }

    func fetch(_ request: URLRequest, maximumBytes: Int) async throws -> RemoteCharacterCardResponse {
        response
    }
}

private actor StubCharacterCardImporter: CharacterCardImporting {
    let card: ParsedCharacterCard

    init(card: ParsedCharacterCard) {
        self.card = card
    }

    func importLocalFile(at url: URL) async throws -> ParsedCharacterCard {
        card
    }

    func importRemoteFile(from value: String) async throws -> ParsedCharacterCard {
        card
    }
}

private struct CharacterManagementFixture {
    let dependencies: AppDependencies
    let rootURL: URL

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

private func makeCharacterCardJSON(
    name: String,
    includesPreservedFields: Bool
) throws -> Data {
    var cardData: [String: Any] = [
        "name": name,
        "description": "安静而敏锐",
        "personality": "慢热",
        "scenario": "在旧书店相遇",
        "first_mes": "你也喜欢这里吗？",
        "mes_example": "{{char}}: 我可以帮你找书。",
        "system_prompt": "保持角色设定",
        "alternate_greetings": ["早上好", "又见面了"],
        "character_book": ["name": "城市旧书店", "entries": []],
        "extensions": ["depth_prompt": "保持自然"]
    ]
    if includesPreservedFields {
        cardData["creator_notes"] = "测试创建者说明"
        cardData["post_history_instructions"] = "保持连贯"
        cardData["tags"] = ["日常", "朋友"]
        cardData["creator"] = "Everly Tests"
        cardData["character_version"] = "1.2"
    }
    return try JSONSerialization.data(withJSONObject: [
        "spec": "chara_card_v2",
        "spec_version": "2.0",
        "data": cardData
    ])
}
