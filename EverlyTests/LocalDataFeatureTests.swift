import Foundation
import XCTest
@testable import Everly

@MainActor
final class LocalDataFeatureTests: XCTestCase {
    func testUsageIncludesStructuredBusinessDataAndPhysicalMedia() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        try seedStructuredData(in: fixture.dependencies)
        _ = try await fixture.dependencies.mediaStore.save(
            Data(repeating: 1, count: 19),
            kind: .image,
            fileExtension: "png"
        )
        _ = try await fixture.dependencies.mediaStore.save(
            Data(repeating: 2, count: 23),
            kind: .audio,
            fileExtension: "m4a"
        )
        _ = try await fixture.dependencies.mediaStore.save(
            Data(repeating: 3, count: 17),
            kind: .file,
            fileExtension: "txt"
        )

        let usage = try await fixture.dependencies.localDataService.usage()

        XCTAssertGreaterThan(usage.chats, 0)
        XCTAssertGreaterThan(usage.memories, 0)
        XCTAssertGreaterThan(usage.moments, 0)
        XCTAssertEqual(usage.images, 19)
        XCTAssertEqual(usage.audio, 23)
        XCTAssertEqual(usage.bytes(for: .files), 17)
        XCTAssertGreaterThan(usage.other, 0)
        XCTAssertEqual(
            usage.total,
            usage.chats + usage.memories + usage.moments
                + usage.images + usage.audio + usage.files + usage.other
        )
    }

    func testFileOnlyClearKeepsMessageAndOtherAttachments() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        try seedStructuredData(in: dependencies)
        let file = try await dependencies.mediaStore.save(Data("Text".utf8), kind: .file, fileExtension: "txt")
        let image = try await dependencies.mediaStore.save(Data([1, 2, 3]), kind: .image, fileExtension: "png")
        var message = try XCTUnwrap(
            try dependencies.conversationRepository.fetchMessages(conversationID: "conversation").first
        )
        let document = makeAttachment(id: "file", messageID: message.id, kind: .file, path: file.relativePath)
        let picture = makeAttachment(id: "image", messageID: message.id, kind: .image, path: image.relativePath)
        try dependencies.attachmentRepository.save(document)
        try dependencies.attachmentRepository.save(picture)
        message.attachmentIDs = [document.id, picture.id]
        try dependencies.conversationRepository.save(message)

        try await dependencies.localDataService.clear(categories: [.files], deletesAllBusinessData: false)

        XCTAssertNil(try dependencies.attachmentRepository.attachment(id: document.id))
        XCTAssertNotNil(try dependencies.attachmentRepository.attachment(id: picture.id))
        let saved = try dependencies.conversationRepository.fetchMessages(conversationID: "conversation").first
        XCTAssertEqual(saved?.attachmentIDs, [picture.id])
        XCTAssertEqual(saved?.text, message.text)
        let pictureBytes = try await dependencies.mediaStore.data(for: image.relativePath)
        XCTAssertEqual(pictureBytes, Data([1, 2, 3]))
        await assertMediaMissing(file.relativePath, in: dependencies)
    }

    func testCombinedChatAndImageClearRemovesReferencesAvatarsAndMediaOnlyOnce() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies

        let avatar = try await dependencies.mediaStore.save(
            Data(repeating: 3, count: 11),
            kind: .image,
            fileExtension: "png"
        )
        try seedStructuredData(in: dependencies, avatarPath: avatar.relativePath)
        let seededMemories = try dependencies.memoryRepository.fetchMemories(characterID: "character")
        var savedMemory = try XCTUnwrap(seededMemories.first { $0.source == .conversation })
        let momentMemory = try XCTUnwrap(seededMemories.first { $0.source == .momentInteraction })
        savedMemory.id = "explicit-save"
        savedMemory.source = .userEntry
        try dependencies.memoryRepository.save(savedMemory)
        var profile = try dependencies.profileRepository.fetchProfile()
        profile.avatarPath = avatar.relativePath
        try dependencies.profileRepository.save(profile)

        let image = try await dependencies.mediaStore.save(
            Data(repeating: 4, count: 13),
            kind: .image,
            fileExtension: "png"
        )
        let audio = try await dependencies.mediaStore.save(
            Data(repeating: 5, count: 17),
            kind: .audio,
            fileExtension: "m4a"
        )
        let message = try XCTUnwrap(
            try dependencies.conversationRepository.fetchMessages(conversationID: "conversation").first
        )
        let imageAttachment = makeAttachment(
            id: "image-attachment",
            messageID: message.id,
            kind: .image,
            path: image.relativePath
        )
        let audioAttachment = makeAttachment(
            id: "audio-attachment",
            messageID: message.id,
            kind: .audio,
            path: audio.relativePath
        )
        try dependencies.attachmentRepository.save(imageAttachment)
        try dependencies.attachmentRepository.save(audioAttachment)
        var updatedMessage = message
        updatedMessage.attachmentIDs = [imageAttachment.id, audioAttachment.id]
        try dependencies.conversationRepository.save(updatedMessage)

        try await dependencies.localDataService.clear(
            categories: [.chats, .images],
            deletesAllBusinessData: false
        )

        XCTAssertTrue(try dependencies.conversationRepository.fetchConversations().isEmpty)
        XCTAssertTrue(try dependencies.conversationRepository.fetchMessages(conversationID: "conversation").isEmpty)
        XCTAssertTrue(try dependencies.attachmentRepository.fetchAttachments().isEmpty)
        XCTAssertNil(try dependencies.characterRepository.character(id: "character")?.avatarPath)
        XCTAssertNil(try dependencies.profileRepository.fetchProfile().avatarPath)
        XCTAssertEqual(
            Set(try dependencies.memoryRepository.fetchMemories(characterID: nil)), [savedMemory, momentMemory]
        )
        XCTAssertEqual(try dependencies.momentRepository.fetchMoments().count, 1)
        await assertMediaMissing(avatar.relativePath, in: dependencies)
        await assertMediaMissing(image.relativePath, in: dependencies)
        await assertMediaMissing(audio.relativePath, in: dependencies)
    }

    func testImageOnlyClearKeepsChatsAndMomentsButRemovesAttachmentIDs() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        try seedStructuredData(in: dependencies)
        let memories = Set(try dependencies.memoryRepository.fetchMemories(characterID: nil))
        let stored = try await dependencies.mediaStore.save(
            Data(repeating: 6, count: 29),
            kind: .image,
            fileExtension: "png"
        )
        let attachment = makeAttachment(
            id: "shared-image",
            messageID: "message",
            momentID: "moment",
            kind: .image,
            path: stored.relativePath
        )
        try dependencies.attachmentRepository.save(attachment)
        var message = try XCTUnwrap(
            try dependencies.conversationRepository.fetchMessages(conversationID: "conversation").first
        )
        message.attachmentIDs = [attachment.id]
        try dependencies.conversationRepository.save(message)
        var moment = try XCTUnwrap(try dependencies.momentRepository.moment(id: "moment"))
        moment.imageAttachmentIDs = [attachment.id]
        try dependencies.momentRepository.save(moment)

        try await dependencies.localDataService.clear(
            categories: [.images],
            deletesAllBusinessData: false
        )

        XCTAssertEqual(try dependencies.conversationRepository.fetchConversations().count, 1)
        XCTAssertEqual(
            try dependencies.conversationRepository.fetchMessages(conversationID: "conversation").first?.attachmentIDs,
            []
        )
        XCTAssertEqual(try dependencies.momentRepository.moment(id: "moment")?.imageAttachmentIDs, [])
        XCTAssertNil(try dependencies.attachmentRepository.attachment(id: attachment.id))
        XCTAssertEqual(Set(try dependencies.memoryRepository.fetchMemories(characterID: nil)), memories)
        await assertMediaMissing(stored.relativePath, in: dependencies)
    }

    func testMemoryClearKeepsCharactersChatsMomentsAndModelConfigurations() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        try seedStructuredData(in: dependencies)

        try await dependencies.localDataService.clear(
            categories: [.memories],
            deletesAllBusinessData: false
        )

        XCTAssertTrue(try dependencies.memoryRepository.fetchMemories(characterID: nil).isEmpty)
        XCTAssertNil(try dependencies.memoryRepository.fetchRelationship(characterID: "character"))
        XCTAssertTrue(try dependencies.memoryRepository.fetchGroups().isEmpty)
        XCTAssertEqual(try dependencies.characterRepository.fetchCharacters(includeArchived: true).count, 1)
        XCTAssertEqual(try dependencies.conversationRepository.fetchConversations().count, 1)
        XCTAssertEqual(try dependencies.momentRepository.fetchMoments().count, 1)
        XCTAssertEqual(try dependencies.modelConfigurationRepository.fetchConfigurations().count, 1)
    }

    func testMomentClearRemovesRelatedMediaAndReferencesButKeepsChatsAndMemories() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        try seedStructuredData(in: dependencies)
        let stored = try await dependencies.mediaStore.save(
            Data(repeating: 7, count: 31),
            kind: .image,
            fileExtension: "png"
        )
        let attachment = makeAttachment(
            id: "moment-image",
            messageID: "message",
            momentID: "moment",
            kind: .image,
            path: stored.relativePath
        )
        try dependencies.attachmentRepository.save(attachment)
        var message = try XCTUnwrap(
            try dependencies.conversationRepository.fetchMessages(conversationID: "conversation").first
        )
        message.attachmentIDs = [attachment.id]
        try dependencies.conversationRepository.save(message)

        try await dependencies.localDataService.clear(
            categories: [.moments],
            deletesAllBusinessData: false
        )

        XCTAssertTrue(try dependencies.momentRepository.fetchMoments().isEmpty)
        XCTAssertTrue(try dependencies.momentRepository.fetchComments(momentID: "moment").isEmpty)
        XCTAssertTrue(try dependencies.momentRepository.fetchReactions(momentID: "moment").isEmpty)
        XCTAssertNil(try dependencies.attachmentRepository.attachment(id: attachment.id))
        XCTAssertEqual(
            try dependencies.conversationRepository.fetchMessages(conversationID: "conversation").first?.attachmentIDs,
            []
        )
        XCTAssertEqual(try dependencies.conversationRepository.fetchConversations().count, 1)
        XCTAssertEqual(try dependencies.memoryRepository.fetchMemories(characterID: nil).count, 1)
        await assertMediaMissing(stored.relativePath, in: dependencies)
    }

    func testAudioClearKeepsMessagesAndOtherCategoriesButRemovesAudioReferences() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        try seedStructuredData(in: dependencies)
        let memories = Set(try dependencies.memoryRepository.fetchMemories(characterID: nil))
        let stored = try await dependencies.mediaStore.save(
            Data(repeating: 8, count: 37),
            kind: .audio,
            fileExtension: "m4a"
        )
        let attachment = makeAttachment(
            id: "audio-only",
            messageID: "message",
            kind: .audio,
            path: stored.relativePath
        )
        try dependencies.attachmentRepository.save(attachment)
        var message = try XCTUnwrap(
            try dependencies.conversationRepository.fetchMessages(conversationID: "conversation").first
        )
        message.attachmentIDs = [attachment.id]
        try dependencies.conversationRepository.save(message)

        try await dependencies.localDataService.clear(
            categories: [.audio],
            deletesAllBusinessData: false
        )

        XCTAssertEqual(try dependencies.conversationRepository.fetchConversations().count, 1)
        XCTAssertEqual(
            try dependencies.conversationRepository.fetchMessages(conversationID: "conversation").first?.attachmentIDs,
            []
        )
        XCTAssertNil(try dependencies.attachmentRepository.attachment(id: attachment.id))
        XCTAssertEqual(Set(try dependencies.memoryRepository.fetchMemories(characterID: nil)), memories)
        XCTAssertEqual(try dependencies.momentRepository.fetchMoments().count, 1)
        await assertMediaMissing(stored.relativePath, in: dependencies)
    }

    func testFullBusinessClearPreservesModelConfigurationUntilSeparateDeletion() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        try seedStructuredData(in: dependencies)

        try await dependencies.localDataService.clear(
            categories: Set(LocalDataCategory.allCases),
            deletesAllBusinessData: true
        )

        XCTAssertTrue(try dependencies.characterRepository.fetchCharacters(includeArchived: true).isEmpty)
        XCTAssertTrue(try dependencies.conversationRepository.fetchConversations().isEmpty)
        XCTAssertTrue(try dependencies.memoryRepository.fetchMemories(characterID: nil).isEmpty)
        XCTAssertTrue(try dependencies.momentRepository.fetchMoments().isEmpty)
        XCTAssertEqual(try dependencies.modelConfigurationRepository.fetchConfigurations().first?.apiKey, "secret-key")

        try await dependencies.localDataService.deleteModelConfigurations()

        XCTAssertTrue(try dependencies.modelConfigurationRepository.fetchConfigurations().isEmpty)
    }

    func testDeletionPlanRejectsConcurrentRecordChanges() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        try seedStructuredData(in: dependencies)
        let plan = try dependencies.localDataRepository.makeDeletionPlan(
            categories: [.chats],
            deletesAllBusinessData: false
        )
        try dependencies.memoryRepository.save(EverlyMemory(
            id: "concurrent-memory",
            characterID: "character",
            conversationID: nil,
            kind: .event,
            title: "New",
            detail: "Changed after confirmation",
            occurredAt: nil,
            createdAt: .now,
            updatedAt: .now
        ))

        XCTAssertThrowsError(try dependencies.localDataRepository.apply(plan)) { error in
            XCTAssertEqual(error as? EverlyError, .persistenceFailed)
        }
        XCTAssertEqual(try dependencies.conversationRepository.fetchConversations().count, 1)
    }

    func testDatabaseFailureRollsBackStagedMedia() async throws {
        let mediaStore = LocalDataMediaStoreSpy()
        let repository = FailingLocalDataRepository()
        let service = LocalDataService(
            repository: repository,
            modelConfigurationRepository: LocalDataModelConfigurationRepositoryStub(),
            mediaStore: mediaStore
        )

        do {
            try await service.clear(categories: [.images], deletesAllBusinessData: false)
            XCTFail("Expected persistence failure")
        } catch {
            XCTAssertEqual(error as? EverlyError, .persistenceFailed)
        }

        let snapshot = await mediaStore.snapshot()
        XCTAssertEqual(snapshot.stagedPaths, ["Images/test.png"])
        XCTAssertEqual(snapshot.rollbackCount, 1)
        XCTAssertEqual(snapshot.commitCount, 0)
        XCTAssertEqual(snapshot.orphanCleanupCount, 0)
    }

    private func makeFixture() throws -> LocalDataFixture {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Everly-LocalData-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        return LocalDataFixture(
            dependencies: try AppDependencies.inMemory(applicationSupportURL: rootURL),
            rootURL: rootURL
        )
    }

    private func seedStructuredData(in dependencies: AppDependencies, avatarPath: String? = nil) throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var character = makeCharacter()
        character.avatarPath = avatarPath
        try dependencies.characterRepository.save(character)
        try dependencies.conversationRepository.save(EverlyConversation(
            id: "conversation",
            title: "Chat",
            kind: .direct,
            participantIDs: ["character"],
            participantOrder: ["character"],
            groupReplyMode: .automatic,
            selectedResponderID: "character",
            generatesVoiceReplies: false,
            isPinned: false,
            lastReadAt: now,
            createdAt: now,
            updatedAt: now
        ))
        try dependencies.conversationRepository.save(EverlyMessage(
            id: "message",
            conversationID: "conversation",
            senderID: EverlyUserProfile.currentUserID,
            senderName: "User",
            role: .user,
            text: "Hello",
            status: .sent,
            errorCode: nil,
            attachmentIDs: [],
            replacesMessageID: nil,
            createdAt: now,
            updatedAt: now
        ))
        try dependencies.memoryRepository.save(EverlyMemory(
            id: "memory",
            characterID: "character",
            conversationID: "conversation",
            kind: .event,
            title: "Met",
            detail: "First chat",
            occurredAt: now,
            createdAt: now,
            updatedAt: now
        ))
        try dependencies.memoryRepository.save(EverlyRelationship(
            id: "relationship",
            characterID: "character",
            stage: .friend,
            closeness: 30,
            updatedAt: now
        ))
        try dependencies.memoryRepository.save(EverlyRelationshipGroup(
            id: "group",
            title: "Friends",
            characterIDs: ["character"],
            createdAt: now,
            updatedAt: now
        ))
        try dependencies.momentRepository.save(EverlyMoment(
            id: "moment",
            authorID: "character",
            text: "A moment",
            visibility: .everyone,
            city: nil,
            mood: nil,
            imageAttachmentIDs: [],
            isGenerated: true,
            createdAt: now,
            updatedAt: now
        ))
        try dependencies.momentRepository.save(EverlyMomentComment(
            id: "comment",
            momentID: "moment",
            authorID: EverlyUserProfile.currentUserID,
            text: "Nice",
            replyingToCommentID: nil,
            replyingToAuthorID: nil,
            createdAt: now
        ))
        try dependencies.momentRepository.save(EverlyMomentReaction(
            id: "reaction",
            momentID: "moment",
            actorID: EverlyUserProfile.currentUserID,
            kind: .like,
            createdAt: now
        ))
        try dependencies.profileRepository.save(EverlyUserProfile(
            id: EverlyUserProfile.currentUserID,
            nickname: "User",
            preferredAddress: "Friend",
            relationshipPace: UserRelationshipPace.natural.rawValue,
            interests: "Reading",
            avatarPath: nil,
            updatedAt: now
        ))
        try dependencies.profileRepository.save(.defaults)
        try dependencies.modelConfigurationRepository.save(ModelServiceConfiguration(
            capability: .chat,
            baseURL: "https://example.com/v1",
            apiKey: "secret-key",
            modelName: "model",
            isEnabled: true,
            followsChatConfiguration: false,
            updatedAt: now
        ))
    }

    private func makeCharacter() -> EverlyCharacter {
        EverlyCharacter(
            id: "character",
            name: "Character",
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

    private func makeAttachment(
        id: String,
        messageID: String? = nil,
        momentID: String? = nil,
        kind: AttachmentKind,
        path: String
    ) -> EverlyAttachment {
        EverlyAttachment(
            id: id,
            messageID: messageID,
            momentID: momentID,
            kind: kind,
            relativePath: path,
            thumbnailRelativePath: nil,
            mimeType: kind == .image ? "image/png" : "audio/mp4",
            transcript: nil,
            byteCount: 1,
            createdAt: .now
        )
    }

    private func assertMediaMissing(_ path: String, in dependencies: AppDependencies) async {
        do {
            _ = try await dependencies.mediaStore.data(for: path)
            XCTFail("Expected media to be deleted: \(path)")
        } catch {
            XCTAssertEqual(error as? EverlyError, .mediaFileMissing)
        }
    }
}

private struct LocalDataFixture {
    let dependencies: AppDependencies
    let rootURL: URL

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

@MainActor
private final class FailingLocalDataRepository: LocalDataRepository {
    func usageEstimate() throws -> LocalDataUsage { .zero }

    func referencedMediaPaths() throws -> Set<String> { [] }

    func makeDeletionPlan(
        categories: Set<LocalDataCategory>,
        deletesAllBusinessData: Bool
    ) throws -> LocalDataDeletionPlan {
        LocalDataDeletionPlan(
            categories: categories,
            deletesAllBusinessData: deletesAllBusinessData,
            mediaRelativePaths: ["Images/test.png"],
            recordFingerprint: "test"
        )
    }

    func apply(_ plan: LocalDataDeletionPlan) throws {
        throw EverlyError.persistenceFailed
    }
}

@MainActor
private final class LocalDataModelConfigurationRepositoryStub: ModelConfigurationRepository {
    func fetchConfigurations() throws -> [ModelServiceConfiguration] { [] }
    func save(_ configuration: ModelServiceConfiguration) throws { }
    func deleteConfiguration(capability: ModelCapability) throws { }
    func deleteAllConfigurations() throws { }
}

private actor LocalDataMediaStoreSpy: MediaStoring {
    private(set) var stagedPaths: [String] = []
    private(set) var rollbackCount = 0
    private(set) var commitCount = 0
    private(set) var orphanCleanupCount = 0

    func save(_ data: Data, kind: AttachmentKind, fileExtension: String) async throws -> StoredMediaFile {
        StoredMediaFile(relativePath: "", byteCount: 0)
    }

    func data(for relativePath: String) async throws -> Data { Data() }
    func delete(relativePath: String) async throws { }

    func stageDeletion(relativePaths: [String]) async throws -> MediaDeletionTransaction {
        stagedPaths = relativePaths
        return MediaDeletionTransaction(id: "transaction", relativePaths: relativePaths)
    }

    func commitDeletion(_ transaction: MediaDeletionTransaction) async throws {
        commitCount += 1
    }

    func rollbackDeletion(_ transaction: MediaDeletionTransaction) async throws {
        rollbackCount += 1
    }

    func pendingDeletionTransactions() async throws -> [MediaDeletionTransaction] { [] }
    func storageUsage(kind: AttachmentKind?) async throws -> Int64 { 0 }

    func removeOrphanedFiles(keeping relativePaths: Set<String>) async throws {
        orphanCleanupCount += 1
    }

    func snapshot() -> LocalDataMediaStoreSnapshot {
        LocalDataMediaStoreSnapshot(
            stagedPaths: stagedPaths,
            rollbackCount: rollbackCount,
            commitCount: commitCount,
            orphanCleanupCount: orphanCleanupCount
        )
    }
}

private struct LocalDataMediaStoreSnapshot: Sendable {
    let stagedPaths: [String]
    let rollbackCount: Int
    let commitCount: Int
    let orphanCleanupCount: Int
}
