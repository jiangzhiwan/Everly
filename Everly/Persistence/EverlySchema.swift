import Foundation
import SwiftData

@Model
final class CharacterRecord {
    @Attribute(.unique) var id: String
    var name: String
    var avatarPath: String?
    var status: String
    var persona: String
    var scenario: String
    var firstMessage: String
    var exampleDialogue: String
    var systemPrompt: String
    var lorebookJSON: Data?
    var alternateGreetings: [String]
    var extensionsJSON: Data?
    var avatarStyle: String
    var isArchived: Bool
    var chatModelOverride: String?
    var ttsVoice: String?
    var proactiveMessagesEnabled: Bool
    var proactiveMinimumHours: Int
    var proactiveMaximumHours: Int
    var nextProactiveMessageAt: Date?
    var momentsEnabled: Bool
    var momentMinimumHours: Int
    var momentMaximumHours: Int
    var nextMomentAt: Date?
    var createdAt: Date
    var updatedAt: Date

    init(character: EverlyCharacter) {
        id = character.id
        name = character.name
        avatarPath = character.avatarPath
        status = character.status
        persona = character.persona
        scenario = character.scenario
        firstMessage = character.firstMessage
        exampleDialogue = character.exampleDialogue
        systemPrompt = character.systemPrompt
        lorebookJSON = character.lorebookJSON
        alternateGreetings = character.alternateGreetings
        extensionsJSON = character.extensionsJSON
        avatarStyle = character.avatarStyle
        isArchived = character.isArchived
        chatModelOverride = character.chatModelOverride
        ttsVoice = character.ttsVoice
        proactiveMessagesEnabled = character.proactiveMessagesEnabled
        proactiveMinimumHours = character.proactiveMinimumHours
        proactiveMaximumHours = character.proactiveMaximumHours
        nextProactiveMessageAt = character.nextProactiveMessageAt
        momentsEnabled = character.momentsEnabled
        momentMinimumHours = character.momentMinimumHours
        momentMaximumHours = character.momentMaximumHours
        nextMomentAt = character.nextMomentAt
        createdAt = character.createdAt
        updatedAt = character.updatedAt
    }

    func updateActivity(with character: EverlyCharacter) {
        proactiveMessagesEnabled = character.proactiveMessagesEnabled
        proactiveMinimumHours = character.proactiveMinimumHours
        proactiveMaximumHours = character.proactiveMaximumHours
        nextProactiveMessageAt = character.nextProactiveMessageAt
        momentsEnabled = character.momentsEnabled
        momentMinimumHours = character.momentMinimumHours
        momentMaximumHours = character.momentMaximumHours
        nextMomentAt = character.nextMomentAt
        updatedAt = max(updatedAt, character.updatedAt)
    }

    var domainModel: EverlyCharacter {
        EverlyCharacter(
            id: id,
            name: name,
            avatarPath: avatarPath,
            status: status,
            persona: persona,
            scenario: scenario,
            firstMessage: firstMessage,
            exampleDialogue: exampleDialogue,
            systemPrompt: systemPrompt,
            lorebookJSON: lorebookJSON,
            alternateGreetings: alternateGreetings,
            extensionsJSON: extensionsJSON,
            avatarStyle: avatarStyle,
            isArchived: isArchived,
            chatModelOverride: chatModelOverride,
            ttsVoice: ttsVoice,
            proactiveMessagesEnabled: proactiveMessagesEnabled,
            proactiveMinimumHours: proactiveMinimumHours,
            proactiveMaximumHours: proactiveMaximumHours,
            nextProactiveMessageAt: nextProactiveMessageAt,
            momentsEnabled: momentsEnabled,
            momentMinimumHours: momentMinimumHours,
            momentMaximumHours: momentMaximumHours,
            nextMomentAt: nextMomentAt,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}

@Model
final class ConversationRecord {
    @Attribute(.unique) var id: String
    var title: String
    var kindRawValue: String
    var participantIDs: [String]
    var participantOrder: [String]
    var groupReplyModeRawValue: String
    var selectedResponderID: String?
    var generatesVoiceReplies: Bool
    var isPinned: Bool
    var lastReadAt: Date?
    var createdAt: Date
    var updatedAt: Date

    init(conversation: EverlyConversation) {
        id = conversation.id
        title = conversation.title
        kindRawValue = conversation.kind.rawValue
        participantIDs = conversation.participantIDs
        participantOrder = conversation.participantOrder
        groupReplyModeRawValue = conversation.groupReplyMode.rawValue
        selectedResponderID = conversation.selectedResponderID
        generatesVoiceReplies = conversation.generatesVoiceReplies
        isPinned = conversation.isPinned
        lastReadAt = conversation.lastReadAt
        createdAt = conversation.createdAt
        updatedAt = conversation.updatedAt
    }

    func update(with conversation: EverlyConversation) {
        title = conversation.title
        kindRawValue = conversation.kind.rawValue
        participantIDs = conversation.participantIDs
        participantOrder = conversation.participantOrder
        groupReplyModeRawValue = conversation.groupReplyMode.rawValue
        selectedResponderID = conversation.selectedResponderID
        generatesVoiceReplies = conversation.generatesVoiceReplies
        isPinned = conversation.isPinned
        lastReadAt = conversation.lastReadAt
        updatedAt = conversation.updatedAt
    }

    var domainModel: EverlyConversation {
        EverlyConversation(
            id: id,
            title: title,
            kind: EverlyConversationKind(rawValue: kindRawValue) ?? .direct,
            participantIDs: participantIDs,
            participantOrder: participantOrder,
            groupReplyMode: GroupReplyMode(rawValue: groupReplyModeRawValue) ?? .automatic,
            selectedResponderID: selectedResponderID,
            generatesVoiceReplies: generatesVoiceReplies,
            isPinned: isPinned,
            lastReadAt: lastReadAt,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}

@Model
final class MessageRecord {
    @Attribute(.unique) var id: String
    var conversationID: String
    var senderID: String
    var senderName: String
    var roleRawValue: String
    var text: String
    var statusRawValue: String
    var errorCode: String?
    var attachmentIDs: [String]
    var replacesMessageID: String?
    var createdAt: Date
    var updatedAt: Date
    var usesParagraphBubbles: Bool?
    var peachGiftID: Int?

    init(message: EverlyMessage) {
        id = message.id
        conversationID = message.conversationID
        senderID = message.senderID
        senderName = message.senderName
        roleRawValue = message.role.rawValue
        text = message.text
        statusRawValue = message.status.rawValue
        errorCode = message.errorCode
        usesParagraphBubbles = message.usesParagraphBubbles
        peachGiftID = message.peachGiftID
        attachmentIDs = message.attachmentIDs
        replacesMessageID = message.replacesMessageID
        createdAt = message.createdAt
        updatedAt = message.updatedAt
    }

    func update(with message: EverlyMessage) {
        senderID = message.senderID
        senderName = message.senderName
        roleRawValue = message.role.rawValue
        text = message.text
        statusRawValue = message.status.rawValue
        errorCode = message.errorCode
        usesParagraphBubbles = message.usesParagraphBubbles
        peachGiftID = message.peachGiftID
        attachmentIDs = message.attachmentIDs
        replacesMessageID = message.replacesMessageID
        updatedAt = message.updatedAt
    }

    var domainModel: EverlyMessage {
        EverlyMessage(
            id: id,
            conversationID: conversationID,
            senderID: senderID,
            senderName: senderName,
            role: ChatRole(rawValue: roleRawValue) ?? .user,
            text: text,
            status: MessageStatus(rawValue: statusRawValue) ?? .failed,
            errorCode: errorCode,
            attachmentIDs: attachmentIDs,
            replacesMessageID: replacesMessageID,
            createdAt: createdAt,
            updatedAt: updatedAt,
            usesParagraphBubbles: usesParagraphBubbles,
            peachGiftID: peachGiftID
        )
    }
}

@Model
final class AttachmentRecord {
    @Attribute(.unique) var id: String
    var messageID: String?
    var momentID: String?
    var kindRawValue: String
    var relativePath: String
    var thumbnailRelativePath: String?
    var mimeType: String
    var transcript: String?
    var byteCount: Int64
    var createdAt: Date

    init(attachment: EverlyAttachment) {
        id = attachment.id
        messageID = attachment.messageID
        momentID = attachment.momentID
        kindRawValue = attachment.kind.rawValue
        relativePath = attachment.relativePath
        thumbnailRelativePath = attachment.thumbnailRelativePath
        mimeType = attachment.mimeType
        transcript = attachment.transcript
        byteCount = attachment.byteCount
        createdAt = attachment.createdAt
    }

    var domainModel: EverlyAttachment {
        EverlyAttachment(
            id: id,
            messageID: messageID,
            momentID: momentID,
            kind: AttachmentKind(rawValue: kindRawValue) ?? .image,
            relativePath: relativePath,
            thumbnailRelativePath: thumbnailRelativePath,
            mimeType: mimeType,
            transcript: transcript,
            byteCount: byteCount,
            createdAt: createdAt
        )
    }
}

@Model
final class ConversationDigestRecord {
    @Attribute(.unique) var id: String
    var conversationID: String
    var text: String
    var coveredUntil: Date
    var createdAt: Date

    init(digest: ConversationDigest) {
        id = digest.id
        conversationID = digest.conversationID
        text = digest.text
        coveredUntil = digest.coveredUntil
        createdAt = digest.createdAt
    }

    var domainModel: ConversationDigest {
        ConversationDigest(
            id: id,
            conversationID: conversationID,
            text: text,
            coveredUntil: coveredUntil,
            createdAt: createdAt
        )
    }
}

@Model
final class MemoryRecord {
    @Attribute(.unique) var id: String
    var characterID: String
    var conversationID: String?
    var kindRawValue: String
    var title: String
    var detail: String
    var occurredAt: Date?
    var createdAt: Date
    var updatedAt: Date

    init(memory: EverlyMemory) {
        id = memory.id
        characterID = memory.characterID
        conversationID = memory.conversationID
        kindRawValue = memory.kind.rawValue
        title = memory.title
        detail = memory.detail
        occurredAt = memory.occurredAt
        createdAt = memory.createdAt
        updatedAt = memory.updatedAt
    }

    var domainModel: EverlyMemory {
        EverlyMemory(
            id: id,
            characterID: characterID,
            conversationID: conversationID,
            kind: MemoryKind(rawValue: kindRawValue) ?? .event,
            title: title,
            detail: detail,
            occurredAt: occurredAt,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}

@Model
final class RelationshipRecord {
    @Attribute(.unique) var id: String
    @Attribute(.unique) var characterID: String
    var stageRawValue: String
    var closeness: Int
    var updatedAt: Date

    init(relationship: EverlyRelationship) {
        id = relationship.id
        characterID = relationship.characterID
        stageRawValue = relationship.stage.rawValue
        closeness = relationship.closeness
        updatedAt = relationship.updatedAt
    }

    var domainModel: EverlyRelationship {
        EverlyRelationship(
            id: id,
            characterID: characterID,
            stage: RelationshipStage(rawValue: stageRawValue) ?? .acquainted,
            closeness: closeness,
            updatedAt: updatedAt
        )
    }
}

@Model
final class RelationshipGroupRecord {
    @Attribute(.unique) var id: String
    var title: String
    var characterIDs: [String]
    var createdAt: Date
    var updatedAt: Date

    init(group: EverlyRelationshipGroup) {
        id = group.id
        title = group.title
        characterIDs = group.characterIDs
        createdAt = group.createdAt
        updatedAt = group.updatedAt
    }

    var domainModel: EverlyRelationshipGroup {
        EverlyRelationshipGroup(
            id: id,
            title: title,
            characterIDs: characterIDs,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}

@Model
final class MomentRecord {
    @Attribute(.unique) var id: String
    var authorID: String
    var text: String
    var visibilityRawValue: String
    var city: String?
    var mood: String?
    var imageAttachmentIDs: [String]
    var isGenerated: Bool
    var createdAt: Date
    var updatedAt: Date

    init(moment: EverlyMoment) {
        id = moment.id
        authorID = moment.authorID
        text = moment.text
        visibilityRawValue = moment.visibility.rawValue
        city = moment.city
        mood = moment.mood
        imageAttachmentIDs = moment.imageAttachmentIDs
        isGenerated = moment.isGenerated
        createdAt = moment.createdAt
        updatedAt = moment.updatedAt
    }

    var domainModel: EverlyMoment {
        EverlyMoment(
            id: id,
            authorID: authorID,
            text: text,
            visibility: SocialVisibility(rawValue: visibilityRawValue) ?? .everyone,
            city: city,
            mood: mood,
            imageAttachmentIDs: imageAttachmentIDs,
            isGenerated: isGenerated,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}

@Model
final class MomentCommentRecord {
    @Attribute(.unique) var id: String
    var momentID: String
    var authorID: String
    var text: String
    var replyingToCommentID: String?
    var replyingToAuthorID: String?
    var createdAt: Date

    init(comment: EverlyMomentComment) {
        id = comment.id
        momentID = comment.momentID
        authorID = comment.authorID
        text = comment.text
        replyingToCommentID = comment.replyingToCommentID
        replyingToAuthorID = comment.replyingToAuthorID
        createdAt = comment.createdAt
    }

    var domainModel: EverlyMomentComment {
        EverlyMomentComment(
            id: id,
            momentID: momentID,
            authorID: authorID,
            text: text,
            replyingToCommentID: replyingToCommentID,
            replyingToAuthorID: replyingToAuthorID,
            createdAt: createdAt
        )
    }
}

@Model
final class MomentReactionRecord {
    @Attribute(.unique) var id: String
    var momentID: String
    var actorID: String
    var kindRawValue: String
    var createdAt: Date

    init(reaction: EverlyMomentReaction) {
        id = reaction.id
        momentID = reaction.momentID
        actorID = reaction.actorID
        kindRawValue = reaction.kind.rawValue
        createdAt = reaction.createdAt
    }

    var domainModel: EverlyMomentReaction {
        EverlyMomentReaction(
            id: id,
            momentID: momentID,
            actorID: actorID,
            kind: SocialReactionKind(rawValue: kindRawValue) ?? .like,
            createdAt: createdAt
        )
    }
}

@Model
final class ModelConfigurationRecord {
    @Attribute(.unique) var capabilityRawValue: String
    var baseURL: String
    var apiKey: String
    var modelName: String
    var isEnabled: Bool
    var followsChatConfiguration: Bool
    var updatedAt: Date

    init(configuration: ModelServiceConfiguration) {
        capabilityRawValue = configuration.capability.rawValue
        baseURL = configuration.baseURL
        apiKey = configuration.apiKey
        modelName = configuration.modelName
        isEnabled = configuration.isEnabled
        followsChatConfiguration = configuration.followsChatConfiguration
        updatedAt = configuration.updatedAt
    }

    var domainModel: ModelServiceConfiguration? {
        guard let capability = ModelCapability(rawValue: capabilityRawValue) else { return nil }
        return ModelServiceConfiguration(
            capability: capability,
            baseURL: baseURL,
            apiKey: apiKey,
            modelName: modelName,
            isEnabled: isEnabled,
            followsChatConfiguration: followsChatConfiguration,
            updatedAt: updatedAt
        )
    }
}

@Model
final class UserProfileRecord {
    @Attribute(.unique) var id: String
    var nickname: String
    var preferredAddress: String
    var relationshipPace: String
    var interests: String
    var avatarPath: String?
    var updatedAt: Date

    init(profile: EverlyUserProfile) {
        id = profile.id
        nickname = profile.nickname
        preferredAddress = profile.preferredAddress
        relationshipPace = profile.relationshipPace
        interests = profile.interests
        avatarPath = profile.avatarPath
        updatedAt = profile.updatedAt
    }

    var domainModel: EverlyUserProfile {
        EverlyUserProfile(
            id: id,
            nickname: nickname,
            preferredAddress: preferredAddress,
            relationshipPace: relationshipPace,
            interests: interests,
            avatarPath: avatarPath,
            updatedAt: updatedAt
        )
    }
}

@Model
final class AppSettingsRecord {
    @Attribute(.unique) var id: String
    var autoplayVoice: Bool
    var showsTranscription: Bool
    var downloadsOnCellular: Bool
    var locationEnabled: Bool
    var weatherEnabled: Bool
    var calendarEnabled: Bool
    var healthEnabled: Bool
    var updatedAt: Date

    init(settings: EverlyAppSettings) {
        id = settings.id
        autoplayVoice = settings.autoplayVoice
        showsTranscription = settings.showsTranscription
        downloadsOnCellular = settings.downloadsOnCellular
        locationEnabled = settings.locationEnabled
        weatherEnabled = settings.weatherEnabled
        calendarEnabled = settings.calendarEnabled
        healthEnabled = settings.healthEnabled
        updatedAt = settings.updatedAt
    }

    var domainModel: EverlyAppSettings {
        EverlyAppSettings(
            id: id,
            autoplayVoice: autoplayVoice,
            showsTranscription: showsTranscription,
            downloadsOnCellular: downloadsOnCellular,
            locationEnabled: locationEnabled,
            weatherEnabled: weatherEnabled,
            calendarEnabled: calendarEnabled,
            healthEnabled: healthEnabled,
            updatedAt: updatedAt
        )
    }
}

// Keep the original MessageRecord shape in V1–V19 so existing stores retain their schema checksums.
enum LegacyMessageSchema {
    @Model
    final class MessageRecord {
        @Attribute(.unique) var id: String
        var conversationID: String
        var senderID: String
        var senderName: String
        var roleRawValue: String
        var text: String
        var statusRawValue: String
        var errorCode: String?
        var attachmentIDs: [String]
        var replacesMessageID: String?
        var createdAt: Date
        var updatedAt: Date

        init(message: EverlyMessage) {
            id = message.id
            conversationID = message.conversationID
            senderID = message.senderID
            senderName = message.senderName
            roleRawValue = message.role.rawValue
            text = message.text
            statusRawValue = message.status.rawValue
            errorCode = message.errorCode
            attachmentIDs = message.attachmentIDs
            replacesMessageID = message.replacesMessageID
            createdAt = message.createdAt
            updatedAt = message.updatedAt
        }

        func update(with message: EverlyMessage) {
            senderID = message.senderID
            senderName = message.senderName
            roleRawValue = message.role.rawValue
            text = message.text
            statusRawValue = message.status.rawValue
            errorCode = message.errorCode
            attachmentIDs = message.attachmentIDs
            replacesMessageID = message.replacesMessageID
            updatedAt = message.updatedAt
        }

        var domainModel: EverlyMessage {
            EverlyMessage(
                id: id,
                conversationID: conversationID,
                senderID: senderID,
                senderName: senderName,
                role: ChatRole(rawValue: roleRawValue) ?? .user,
                text: text,
                status: MessageStatus(rawValue: statusRawValue) ?? .failed,
                errorCode: errorCode,
                attachmentIDs: attachmentIDs,
                replacesMessageID: replacesMessageID,
                createdAt: createdAt,
                updatedAt: updatedAt
            )
        }
    }
}

/// Version one is intentionally explicit so later releases can migrate local data safely.
enum EverlySchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)

    static var models: [any PersistentModel.Type] {
        [
            CharacterRecord.self,
            ConversationRecord.self,
            LegacyMessageSchema.MessageRecord.self,
            AttachmentRecord.self,
            ConversationDigestRecord.self,
            MemoryRecord.self,
            RelationshipRecord.self,
            RelationshipGroupRecord.self,
            MomentRecord.self,
            MomentCommentRecord.self,
            MomentReactionRecord.self,
            ModelConfigurationRecord.self,
            UserProfileRecord.self,
            AppSettingsRecord.self
        ]
    }
}

enum EverlySchemaV2: VersionedSchema {
    static let versionIdentifier = Schema.Version(2, 0, 0)

    static var models: [any PersistentModel.Type] {
        EverlySchemaV1.models + [LocalWorkRecord.self]
    }
}

enum EverlySchemaV3: VersionedSchema {
    static let versionIdentifier = Schema.Version(3, 0, 0)

    static var models: [any PersistentModel.Type] {
        EverlySchemaV2.models + [DocumentAttachmentRecord.self]
    }
}

enum EverlySchemaV4: VersionedSchema {
    static let versionIdentifier = Schema.Version(4, 0, 0)

    static var models: [any PersistentModel.Type] {
        EverlySchemaV3.models + [CharacterLockRecord.self]
    }
}

enum EverlySchemaV5: VersionedSchema {
    static let versionIdentifier = Schema.Version(5, 0, 0)

    static var models: [any PersistentModel.Type] {
        EverlySchemaV4.models + [
            ConfirmedRelationshipRecord.self, RelationshipProposalRecord.self, RelationshipEventRecord.self
        ]
    }
}

enum EverlySchemaV6: VersionedSchema {
    static let versionIdentifier = Schema.Version(6, 0, 0)
    static var models: [any PersistentModel.Type] { EverlySchemaV5.models + [CharacterIdentityRecord.self] }
}

enum EverlySchemaV7: VersionedSchema {
    static let versionIdentifier = Schema.Version(7, 0, 0)
    static var models: [any PersistentModel.Type] { EverlySchemaV6.models + [DocumentExtractionRecord.self] }
}

enum EverlySchemaV8: VersionedSchema {
    static let versionIdentifier = Schema.Version(8, 0, 0)
    static var models: [any PersistentModel.Type] { EverlySchemaV7.models + [
        CharacterEmotionRecord.self,
        CharacterLifeEventRecord.self,
        CharacterSocialBondRecord.self,
        CharacterSocialEventRecord.self,
        KeepsakeReferenceRecord.self,
        ResourceUsageTallyRecord.self
    ] }
}

/// V9 adds MemoryMetadataRecord: per-memory source, importance and visibility
/// boundary. The base MemoryRecord stays unchanged so V8 → V9 is the same
/// add-a-class lightweight pattern as previous versions.
enum EverlySchemaV9: VersionedSchema {
    static let versionIdentifier = Schema.Version(9, 0, 0)
    static var models: [any PersistentModel.Type] { EverlySchemaV8.models + [MemoryMetadataRecord.self] }
}

enum EverlySchemaV10: VersionedSchema {
    static let versionIdentifier = Schema.Version(10, 0, 0)
    static var models: [any PersistentModel.Type] { EverlySchemaV9.models + [DocumentIndexRecord.self] }
}

enum EverlySchemaV11: VersionedSchema {
    static let versionIdentifier = Schema.Version(11, 0, 0)
    static var models: [any PersistentModel.Type] { EverlySchemaV10.models + [MemoryProvenanceRecord.self] }
}

enum EverlySchemaV12: VersionedSchema {
    static let versionIdentifier = Schema.Version(12, 0, 0)
    static var models: [any PersistentModel.Type] { EverlySchemaV11.models + [VisibleContentVectorRecord.self] }
}

enum EverlySchemaV13: VersionedSchema {
    static let versionIdentifier = Schema.Version(13, 0, 0)
    static var models: [any PersistentModel.Type] { EverlySchemaV12.models + [ChatExcerptRecord.self] }
}

enum EverlySchemaV14: VersionedSchema {
    static let versionIdentifier = Schema.Version(14, 0, 0)
    static var models: [any PersistentModel.Type] { EverlySchemaV13.models + [GroupMessageAudienceRecord.self] }
}

enum EverlySchemaV15: VersionedSchema {
    static let versionIdentifier = Schema.Version(15, 0, 0)
    static var models: [any PersistentModel.Type] { EverlySchemaV14.models + [RelationshipGrowthRecord.self] }
}

enum EverlySchemaV16: VersionedSchema {
    static let versionIdentifier = Schema.Version(16, 0, 0)
    static var models: [any PersistentModel.Type] { EverlySchemaV15.models + [ChatEventRecord.self] }
}

enum EverlySchemaV17: VersionedSchema {
    static let versionIdentifier = Schema.Version(17, 0, 0)
    static var models: [any PersistentModel.Type] { EverlySchemaV16.models + [MomentMetadataRecord.self] }
}

enum EverlySchemaV18: VersionedSchema {
    static let versionIdentifier = Schema.Version(18, 0, 0)
    static var models: [any PersistentModel.Type] { EverlySchemaV17.models + [BackupTombstoneRecord.self] }
}

enum EverlySchemaV19: VersionedSchema {
    static let versionIdentifier = Schema.Version(19, 0, 0)
    static var models: [any PersistentModel.Type] { EverlySchemaV18.models + [LocalPreferenceRecord.self] }
}

private enum ParagraphMessageSchema {
    @Model
    final class MessageRecord {
        @Attribute(.unique) var id: String
        var conversationID: String
        var senderID: String
        var senderName: String
        var roleRawValue: String
        var text: String
        var statusRawValue: String
        var errorCode: String?
        var attachmentIDs: [String]
        var replacesMessageID: String?
        var createdAt: Date
        var updatedAt: Date
        var usesParagraphBubbles: Bool?

        init(message: EverlyMessage) {
            id = message.id
            conversationID = message.conversationID
            senderID = message.senderID
            senderName = message.senderName
            roleRawValue = message.role.rawValue
            text = message.text
            statusRawValue = message.status.rawValue
            errorCode = message.errorCode
            usesParagraphBubbles = message.usesParagraphBubbles
            attachmentIDs = message.attachmentIDs
            replacesMessageID = message.replacesMessageID
            createdAt = message.createdAt
            updatedAt = message.updatedAt
        }

        func update(with message: EverlyMessage) {
            senderID = message.senderID
            senderName = message.senderName
            roleRawValue = message.role.rawValue
            text = message.text
            statusRawValue = message.status.rawValue
            errorCode = message.errorCode
            usesParagraphBubbles = message.usesParagraphBubbles
            attachmentIDs = message.attachmentIDs
            replacesMessageID = message.replacesMessageID
            updatedAt = message.updatedAt
        }

        var domainModel: EverlyMessage {
            EverlyMessage(
                id: id,
                conversationID: conversationID,
                senderID: senderID,
                senderName: senderName,
                role: ChatRole(rawValue: roleRawValue) ?? .user,
                text: text,
                status: MessageStatus(rawValue: statusRawValue) ?? .failed,
                errorCode: errorCode,
                attachmentIDs: attachmentIDs,
                replacesMessageID: replacesMessageID,
                createdAt: createdAt,
                updatedAt: updatedAt,
                usesParagraphBubbles: usesParagraphBubbles
            )
        }
    }
}

enum EverlySchemaV20: VersionedSchema {
    static let versionIdentifier = Schema.Version(20, 0, 0)

    static var models: [any PersistentModel.Type] {
        EverlySchemaV19.models.map { model in
            model == LegacyMessageSchema.MessageRecord.self ? ParagraphMessageSchema.MessageRecord.self : model
        }
    }
}

enum EverlySchemaV21: VersionedSchema {
    static let versionIdentifier = Schema.Version(21, 0, 0)

    static var models: [any PersistentModel.Type] {
        EverlySchemaV20.models.map { model in
            model == ParagraphMessageSchema.MessageRecord.self ? MessageRecord.self : model
        }
    }
}

enum EverlyMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [
            EverlySchemaV1.self, EverlySchemaV2.self, EverlySchemaV3.self, EverlySchemaV4.self, EverlySchemaV5.self,
            EverlySchemaV6.self, EverlySchemaV7.self, EverlySchemaV8.self, EverlySchemaV9.self, EverlySchemaV10.self,
            EverlySchemaV11.self, EverlySchemaV12.self, EverlySchemaV13.self, EverlySchemaV14.self, EverlySchemaV15.self,
            EverlySchemaV16.self, EverlySchemaV17.self, EverlySchemaV18.self, EverlySchemaV19.self,
            EverlySchemaV20.self, EverlySchemaV21.self
        ]
    }
    static var stages: [MigrationStage] {
        [
            .lightweight(fromVersion: EverlySchemaV1.self, toVersion: EverlySchemaV2.self),
            .lightweight(fromVersion: EverlySchemaV2.self, toVersion: EverlySchemaV3.self),
            .lightweight(fromVersion: EverlySchemaV3.self, toVersion: EverlySchemaV4.self),
            .lightweight(fromVersion: EverlySchemaV4.self, toVersion: EverlySchemaV5.self),
            .lightweight(fromVersion: EverlySchemaV5.self, toVersion: EverlySchemaV6.self),
            .lightweight(fromVersion: EverlySchemaV6.self, toVersion: EverlySchemaV7.self),
            .lightweight(fromVersion: EverlySchemaV7.self, toVersion: EverlySchemaV8.self),
            .lightweight(fromVersion: EverlySchemaV8.self, toVersion: EverlySchemaV9.self),
            .lightweight(fromVersion: EverlySchemaV9.self, toVersion: EverlySchemaV10.self),
            .lightweight(fromVersion: EverlySchemaV10.self, toVersion: EverlySchemaV11.self),
            .lightweight(fromVersion: EverlySchemaV11.self, toVersion: EverlySchemaV12.self),
            .lightweight(fromVersion: EverlySchemaV12.self, toVersion: EverlySchemaV13.self),
            .lightweight(fromVersion: EverlySchemaV13.self, toVersion: EverlySchemaV14.self),
            .lightweight(fromVersion: EverlySchemaV14.self, toVersion: EverlySchemaV15.self),
            .lightweight(fromVersion: EverlySchemaV15.self, toVersion: EverlySchemaV16.self),
            .lightweight(fromVersion: EverlySchemaV16.self, toVersion: EverlySchemaV17.self),
            .lightweight(fromVersion: EverlySchemaV17.self, toVersion: EverlySchemaV18.self),
            .lightweight(fromVersion: EverlySchemaV18.self, toVersion: EverlySchemaV19.self),
            .lightweight(fromVersion: EverlySchemaV19.self, toVersion: EverlySchemaV20.self),
            .lightweight(fromVersion: EverlySchemaV20.self, toVersion: EverlySchemaV21.self)
        ]
    }
}

enum EverlyModelContainerFactory {
    static func make(
        isStoredInMemoryOnly: Bool = false,
        storage: EverlyStorageLocation? = nil
    ) throws -> ModelContainer {
        let schema = Schema(versionedSchema: EverlySchemaV21.self)
        let configuration: ModelConfiguration
        if isStoredInMemoryOnly {
            configuration = ModelConfiguration("Everly", schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        } else {
            let location = try storage ?? EverlyStorageLocation.live()
            try FileManager.default.createDirectory(at: location.directory, withIntermediateDirectories: true)
            configuration = ModelConfiguration("Everly", schema: schema, url: location.database, cloudKitDatabase: .none)
        }
        return try ModelContainer(
            for: schema,
            migrationPlan: EverlyMigrationPlan.self,
            configurations: [configuration]
        )
    }
}
