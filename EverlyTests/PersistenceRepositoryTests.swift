import Foundation
import XCTest
@testable import Everly

@MainActor
final class PersistenceRepositoryTests: XCTestCase {
    func testRepositoriesRoundTripCoreDomainData() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let character = makeCharacter(id: "character-1", now: now)
        try fixture.dependencies.characterRepository.save(character)

        let conversation = EverlyConversation(
            id: "conversation-1",
            title: character.name,
            kind: .direct,
            participantIDs: [character.id],
            participantOrder: [character.id],
            groupReplyMode: .automatic,
            selectedResponderID: character.id,
            generatesVoiceReplies: true,
            isPinned: true,
            lastReadAt: now,
            createdAt: now,
            updatedAt: now
        )
        try fixture.dependencies.conversationRepository.save(conversation)

        let message = EverlyMessage(
            id: "message-1",
            conversationID: conversation.id,
            senderID: EverlyUserProfile.currentUserID,
            senderName: "我",
            role: .user,
            text: "你好",
            status: .sent,
            errorCode: nil,
            attachmentIDs: ["attachment-1"],
            replacesMessageID: nil,
            createdAt: now,
            updatedAt: now
        )
        try fixture.dependencies.conversationRepository.save(message)

        let digest = ConversationDigest(
            id: "digest-1",
            conversationID: conversation.id,
            text: "此前聊过茶。",
            coveredUntil: now,
            createdAt: now
        )
        try fixture.dependencies.conversationRepository.save(digest)

        let attachment = EverlyAttachment(
            id: "attachment-1",
            messageID: message.id,
            momentID: nil,
            kind: .image,
            relativePath: "Images/image.png",
            thumbnailRelativePath: "Images/image-thumb.png",
            mimeType: "image/png",
            transcript: nil,
            byteCount: 128,
            createdAt: now
        )
        try fixture.dependencies.attachmentRepository.save(attachment)

        let memory = EverlyMemory(
            id: "memory-1",
            characterID: character.id,
            conversationID: conversation.id,
            kind: .preference,
            title: "喜欢茶",
            detail: "用户偏好绿茶",
            occurredAt: now,
            createdAt: now,
            updatedAt: now
        )
        try fixture.dependencies.memoryRepository.save(memory)

        let relationship = EverlyRelationship(
            id: "relationship-1",
            characterID: character.id,
            stage: .friend,
            closeness: 42,
            updatedAt: now
        )
        try fixture.dependencies.memoryRepository.save(relationship)

        let group = EverlyRelationshipGroup(
            id: "group-1",
            title: "朋友",
            characterIDs: [character.id],
            createdAt: now,
            updatedAt: now
        )
        try fixture.dependencies.memoryRepository.save(group)

        let profile = EverlyUserProfile(
            id: EverlyUserProfile.currentUserID,
            nickname: "小满",
            preferredAddress: "小满",
            relationshipPace: "慢热",
            interests: "阅读",
            avatarPath: nil,
            updatedAt: now
        )
        try fixture.dependencies.profileRepository.save(profile)

        var settings = EverlyAppSettings.defaults
        settings.autoplayVoice = true
        settings.weatherEnabled = true
        settings.updatedAt = now
        try fixture.dependencies.profileRepository.save(settings)

        let configuration = ModelServiceConfiguration(
            capability: .chat,
            baseURL: "https://example.com/v1",
            apiKey: "test-key",
            modelName: "test-model",
            isEnabled: true,
            followsChatConfiguration: false,
            updatedAt: now
        )
        try fixture.dependencies.modelConfigurationRepository.save(configuration)

        XCTAssertEqual(try fixture.dependencies.characterRepository.character(id: character.id), character)
        XCTAssertEqual(try fixture.dependencies.conversationRepository.conversation(id: conversation.id), conversation)
        XCTAssertEqual(try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversation.id), [message])
        XCTAssertEqual(try fixture.dependencies.conversationRepository.fetchDigests(conversationID: conversation.id), [digest])
        XCTAssertEqual(try fixture.dependencies.attachmentRepository.fetchAttachments(), [attachment])
        XCTAssertEqual(try fixture.dependencies.memoryRepository.fetchMemories(characterID: character.id), [memory])
        XCTAssertEqual(try fixture.dependencies.memoryRepository.fetchRelationship(characterID: character.id), relationship)
        XCTAssertEqual(try fixture.dependencies.memoryRepository.fetchGroups(), [group])
        XCTAssertEqual(try fixture.dependencies.profileRepository.fetchProfile(), profile)
        XCTAssertEqual(try fixture.dependencies.profileRepository.fetchSettings(), settings)
        XCTAssertEqual(try fixture.dependencies.modelConfigurationRepository.fetchConfigurations(), [configuration])
    }

    func testDeletingConversationAlsoDeletesItsMessages() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let conversation = EverlyConversation(
            id: "conversation-1",
            title: "会话",
            kind: .direct,
            participantIDs: [],
            participantOrder: [],
            groupReplyMode: .automatic,
            selectedResponderID: nil,
            generatesVoiceReplies: false,
            isPinned: false,
            lastReadAt: now,
            createdAt: now,
            updatedAt: now
        )
        try fixture.dependencies.conversationRepository.save(conversation)
        try fixture.dependencies.conversationRepository.save(EverlyMessage(
            id: "message-1",
            conversationID: conversation.id,
            senderID: EverlyUserProfile.currentUserID,
            senderName: "我",
            role: .user,
            text: "测试",
            status: .sent,
            errorCode: nil,
            attachmentIDs: [],
            replacesMessageID: nil,
            createdAt: now,
            updatedAt: now
        ))
        try fixture.dependencies.conversationRepository.save(ConversationDigest(
            id: "digest-1",
            conversationID: conversation.id,
            text: "摘要",
            coveredUntil: now,
            createdAt: now
        ))

        try fixture.dependencies.conversationRepository.deleteConversation(id: conversation.id)

        XCTAssertNil(try fixture.dependencies.conversationRepository.conversation(id: conversation.id))
        XCTAssertEqual(try fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversation.id), [])
        XCTAssertEqual(try fixture.dependencies.conversationRepository.fetchDigests(conversationID: conversation.id), [])
    }

    private func makeFixture() throws -> PersistenceFixture {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyPersistenceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        return PersistenceFixture(
            dependencies: try AppDependencies.inMemory(applicationSupportURL: rootURL),
            rootURL: rootURL
        )
    }

    private func makeCharacter(id: String, now: Date) -> EverlyCharacter {
        EverlyCharacter(
            id: id,
            name: "沈知遥",
            avatarPath: "Images/avatar.png",
            status: "在线",
            persona: "温和",
            scenario: "日常",
            firstMessage: "你好",
            exampleDialogue: "示例",
            systemPrompt: "保持角色设定",
            lorebookJSON: Data("{}".utf8),
            alternateGreetings: ["早上好"],
            extensionsJSON: Data("{}".utf8),
            avatarStyle: AvatarStyle.rose.rawValue,
            isArchived: false,
            chatModelOverride: "chat-model",
            ttsVoice: "voice-1",
            proactiveMessagesEnabled: true,
            proactiveMinimumHours: 8,
            proactiveMaximumHours: 24,
            nextProactiveMessageAt: now,
            momentsEnabled: true,
            momentMinimumHours: 8,
            momentMaximumHours: 24,
            nextMomentAt: now,
            createdAt: now,
            updatedAt: now
        )
    }
}

private struct PersistenceFixture {
    let dependencies: AppDependencies
    let rootURL: URL

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}
