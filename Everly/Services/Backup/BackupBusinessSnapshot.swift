import Foundation

/// Explicit V1 export allowlist. Provider secrets, execution leases, device
/// consent and search vectors have no representation in this payload.
struct BackupBusinessSnapshot: Codable, Sendable {
    let characters: [Character]
    let chats: Chats
    let relationships: Relationships
    let activity: Activity
    let timeline: Timeline
    let settings: Settings
    let tombstones: [BackupTombstone]

    struct Character: Codable, Sendable {
        let definition: EverlyCharacter
        let lock: CharacterLock
    }

    struct Chats: Codable, Sendable {
        let conversations: [EverlyConversation]
        let messages: [EverlyMessage]
        let attachments: [EverlyAttachment]
        let documents: [DocumentAttachmentMetadata]
        let extractions: [DocumentExtraction]
        let digests: [ConversationDigest]
        let audiences: [Audience]
        let events: [Event]
        let excerpts: [Excerpt]
    }

    struct Audience: Codable, Sendable {
        let messageID: String
        let conversationID: String
        let participantIDs: [String]
        let createdAt: Date
    }

    struct Event: Codable, Sendable {
        let messageID: String
        let conversationID: String
        let event: ChatEvent
        let createdAt: Date
        let updatedAt: Date
    }

    struct Excerpt: Codable, Sendable {
        let messageID: String
        let sourceConversationID: String
        let sourceMessageID: String
        let sourceVersion: Date
        let createdAt: Date
    }

    struct Relationships: Codable, Sendable {
        let indicators: [EverlyRelationship]
        let groups: [EverlyRelationshipGroup]
        let confirmed: [ConfirmedRelationship]
        let proposals: [RelationshipProposal]
        let events: [RelationshipEvent]
        let growth: [Growth]
        let memories: [EverlyMemory]
        let memorySources: [MemorySource]
    }

    struct Growth: Codable, Sendable {
        let messageID: String
        let conversationID: String
        let characterID: String
        let signal: RelationshipGrowthSignal
        let occurredAt: Date
    }

    struct MemorySource: Codable, Sendable {
        let memoryID: String
        let provenance: ConversationMemoryProvenance
        let updatedAt: Date
    }

    struct Activity: Codable, Sendable {
        let emotions: [Emotion]
        let lifeEvents: [CharacterLifeEvent]
        let bonds: [CharacterSocialBond]
        let socialEvents: [CharacterSocialEvent]
        let resourceUsage: [ResourceUsageRecord]
        let workReceipts: [WorkReceipt]
    }

    struct Emotion: Codable, Sendable {
        let emotion: CharacterEmotion
        let createdAt: Date
    }

    struct WorkReceipt: Codable, Sendable {
        let id: String
        let kind: LocalWorkOccurrence.Kind
        let scopeID: String
        let dueAt: Date
        let status: LocalWorkStatus
        let attemptCount: Int
        let availableAt: Date
        let createdAt: Date
        let updatedAt: Date
    }

    struct Timeline: Codable, Sendable {
        let moments: [EverlyMoment]
        let comments: [EverlyMomentComment]
        let reactions: [EverlyMomentReaction]
        let keepsakes: [KeepsakeReference]
    }

    struct Settings: Codable, Sendable {
        let profile: EverlyUserProfile?
        let app: EverlyAppSettings?
        let display: DisplayPreferences
        let automation: AutomationPreferences
        let modelServices: [ModelService]
        var displayUpdatedAt: Date? = nil
        var automationUpdatedAt: Date? = nil
    }

    /// Omits the API key from the type itself. Endpoint validation disallows
    /// URL-embedded credentials, query strings, and fragments.
    struct ModelService: Codable, Sendable {
        let capability: ModelCapability
        let baseURL: String
        let modelName: String
        let isEnabled: Bool
        let followsChatConfiguration: Bool
        let updatedAt: Date

        init(_ configuration: ModelServiceConfiguration) throws {
            let endpoint = configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            baseURL = endpoint.isEmpty ? "" : try ModelServiceEndpointValidator.validatedBaseURL(endpoint).absoluteString
            capability = configuration.capability
            modelName = configuration.modelName
            isEnabled = configuration.isEnabled
            followsChatConfiguration = configuration.followsChatConfiguration
            updatedAt = configuration.updatedAt
        }
    }

    var mediaPaths: Set<String> {
        var paths = Set(chats.attachments.map(\.relativePath))
        paths.formUnion(chats.attachments.compactMap(\.thumbnailRelativePath))
        paths.formUnion(characters.compactMap(\.definition.avatarPath))
        if let avatar = settings.profile?.avatarPath { paths.insert(avatar) }
        return paths
    }
}
