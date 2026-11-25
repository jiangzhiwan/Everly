import Foundation

/// The relationship progression maintained by Everly's memory pipeline.
enum RelationshipStage: String, Codable, CaseIterable, Sendable {
    case acquainted
    case friend
    case close
    case bestFriend
}

/// Determines which characters participate in a group-chat turn.
enum GroupReplyMode: String, Codable, CaseIterable, Hashable, Sendable {
    case automatic
    case selected
    case everyone
}

enum EverlyConversationKind: String, Codable, Sendable {
    case direct
    case group
}

enum ChatRole: String, Codable, Sendable {
    case system
    case user
    case assistant
}

enum MessageStatus: String, Codable, Sendable {
    case sending
    case sent
    case failed
}

enum AttachmentKind: String, Codable, Sendable {
    case image
    case audio
    case file
}

/// User-selectable local data categories with explicit, non-overlapping intent.
enum LocalDataCategory: String, CaseIterable, Hashable, Identifiable, Sendable {
    case chats
    case memories
    case moments
    case images
    case audio
    case files

    var id: Self { self }
}

/// Byte totals shown by local data settings. Structured-record estimates are
/// deterministic; media byte counts come from the controlled media directory.
struct LocalDataUsage: Equatable, Sendable {
    var chats: Int64
    var memories: Int64
    var moments: Int64
    var images: Int64
    var audio: Int64
    var other: Int64
    var files: Int64 = 0

    static let zero = LocalDataUsage(
        chats: 0,
        memories: 0,
        moments: 0,
        images: 0,
        audio: 0,
        other: 0
    )

    var total: Int64 {
        chats + memories + moments + images + audio + other + files
    }

    func bytes(for category: LocalDataCategory) -> Int64 {
        switch category {
        case .chats: chats
        case .memories: memories
        case .moments: moments
        case .images: images
        case .audio: audio
        case .files: files
        }
    }
}

/// Immutable deletion plan confirmed by the UI before one repository transaction.
struct LocalDataDeletionPlan: Equatable, Sendable {
    let categories: Set<LocalDataCategory>
    let deletesAllBusinessData: Bool
    let mediaRelativePaths: Set<String>
    let recordFingerprint: String
}

enum MemoryKind: String, Codable, Sendable {
    case person
    case preference
    case event
    case relationship
}

/// Where a memory came from. Source is bookkeeping only: it never widens
/// what the memory may be used for.
enum MemorySource: String, Codable, Sendable {
    /// Extracted from one-to-one conversation analysis.
    case conversation
    /// Consolidated from a conversation digest rather than raw messages.
    case summary
    /// Entered or confirmed explicitly by the user.
    case userEntry
    /// Derived from an event shared only by its participating characters.
    case socialEvent
    case momentInteraction
}

/// Visibility boundary for a memory. `internalOnly` memories never leave the
/// one-to-one context they belong to; `shareable` memories may later be
/// referenced in group or social contexts once those features land.
enum MemoryVisibility: String, Codable, CaseIterable, Sendable {
    case internalOnly
    case shareable
}

enum SocialVisibility: String, Codable, CaseIterable, Hashable, Sendable {
    case everyone
    case closeRelationships
    case privateOnly
}

enum SocialReactionKind: String, Codable, Sendable {
    case like
    case bookmark
}

enum ChatImageLimits {
    static let maximumAttachmentsPerMessage = 9
}

enum MomentLimits {
    static let maximumImages = 9
    static let maximumCharacterActions = 4
}

enum ModelCapability: String, Codable, CaseIterable, Identifiable, Sendable {
    case chat
    case vision
    case imageGeneration
    case speechRecognition
    case speechSynthesis

    var id: Self { self }
}

/// A provider-neutral character used by chat, relationships, and moments.
struct EverlyCharacter: Identifiable, Codable, Hashable, Sendable {
    var id: String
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
    var identity: CharacterIdentity? = nil
}

/// A persisted single or group conversation.
struct EverlyConversation: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var title: String
    var kind: EverlyConversationKind
    var participantIDs: [String]
    var participantOrder: [String]
    var groupReplyMode: GroupReplyMode
    var selectedResponderID: String?
    var generatesVoiceReplies: Bool
    var isPinned: Bool
    var lastReadAt: Date?
    var createdAt: Date
    var updatedAt: Date
}

/// Metadata for media stored outside SwiftData.
struct EverlyAttachment: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var messageID: String?
    var momentID: String?
    var kind: AttachmentKind
    var relativePath: String
    var thumbnailRelativePath: String?
    var mimeType: String
    var transcript: String?
    var byteCount: Int64
    var createdAt: Date
}

/// A chat message. Attachments are referenced by stable identifiers.
struct EverlyMessage: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var conversationID: String
    var senderID: String
    var senderName: String
    var role: ChatRole
    var text: String
    var status: MessageStatus
    var errorCode: String?
    var attachmentIDs: [String]
    var replacesMessageID: String?
    var createdAt: Date
    var updatedAt: Date
    /// nil identifies replies saved before model-directed bubbles were introduced.
    var usesParagraphBubbles: Bool? = nil
    var peachGiftID: Int? = nil
}

struct ConversationDigest: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var conversationID: String
    var text: String
    var coveredUntil: Date
    var createdAt: Date

    /// Length prefixes keep roster identities unambiguous, including imported IDs.
    static func groupSummaryID(conversationID: String, participantIDs: Set<String>) -> String {
        let fields = [conversationID] + participantIDs.sorted()
        return "group-summary-v2:" + fields.map { "\($0.utf8.count):\($0)" }.joined()
    }
}

/// Local evidence available to an analysis. A summary represents the prefix
/// through its cursor, while recent messages are tracked by stable ID.
struct ConversationMemoryProvenance: Codable, Sendable {
    let messageIDs: [String]
    let coveredUntil: Date?
}

/// A structured memory extracted from conversations and interactions.
/// Importance is 0...3 with 0 meaning "unspecified"; visibility defaults to
/// the most restrictive boundary and never widens implicitly.
struct EverlyMemory: Identifiable, Codable, Hashable, Sendable {
    static let maximumPerCharacter = 240

    var id: String
    var characterID: String
    var conversationID: String?
    var kind: MemoryKind
    var title: String
    var detail: String
    var occurredAt: Date?
    var createdAt: Date
    var updatedAt: Date
    var source: MemorySource = .conversation
    var importance: Int = 0
    var visibility: MemoryVisibility = .internalOnly

    /// Keeps stored importance inside the meaningful range.
    static func clampedImportance(_ raw: Int?) -> Int {
        guard let raw else { return 0 }
        return min(3, max(0, raw))
    }
}

struct EverlyRelationship: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var characterID: String
    var stage: RelationshipStage
    var closeness: Int
    var updatedAt: Date
}

struct EverlyRelationshipGroup: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var title: String
    var characterIDs: [String]
    var createdAt: Date
    var updatedAt: Date
}

struct EverlyMoment: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var authorID: String
    var text: String
    var visibility: SocialVisibility
    var city: String?
    var mood: String?
    var imageAttachmentIDs: [String]
    var isGenerated: Bool
    var createdAt: Date
    var updatedAt: Date
    var kind: MomentKind? = nil
    var pendingImagePrompt: String? = nil
}

struct EverlyMomentComment: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var momentID: String
    var authorID: String
    var text: String
    var replyingToCommentID: String?
    var replyingToAuthorID: String?
    var createdAt: Date
}

struct EverlyMomentReaction: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var momentID: String
    var actorID: String
    var kind: SocialReactionKind
    var createdAt: Date
}

/// Connection data for one OpenAI-compatible model capability.
struct ModelServiceConfiguration: Identifiable, Codable, Hashable, Sendable {
    var id: String { capability.rawValue }
    var capability: ModelCapability
    var baseURL: String
    var apiKey: String
    var modelName: String
    var isEnabled: Bool
    var followsChatConfiguration: Bool
    var updatedAt: Date
}

struct EverlyUserProfile: Identifiable, Codable, Hashable, Sendable {
    static let currentUserID = "current-user"

    var id: String
    var nickname: String
    var preferredAddress: String
    var relationshipPace: String
    var interests: String
    var avatarPath: String?
    var updatedAt: Date

    static var empty: EverlyUserProfile {
        EverlyUserProfile(
            id: currentUserID,
            nickname: "",
            preferredAddress: "",
            relationshipPace: "",
            interests: "",
            avatarPath: nil,
            updatedAt: .now
        )
    }
}

/// Canonical values persisted for the user's preferred conversation rhythm.
enum UserRelationshipPace: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case gradual
    case natural
    case proactive

    var id: Self { self }

    var localizedTitle: String {
        switch self {
        case .gradual: AppLocalization.string("慢慢熟悉")
        case .natural: AppLocalization.string("顺其自然")
        case .proactive: AppLocalization.string("主动一些")
        }
    }

    static func resolved(from value: String) -> Self {
        if let value = Self(rawValue: value) { return value }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["慢慢熟悉", "慢熱", "慢热", "Take it slowly"].contains(normalized) {
            return .gradual
        }
        if ["主动一些", "主動一些", "More proactive"].contains(normalized) {
            return .proactive
        }
        return .natural
    }
}

/// Editable profile input kept independent of persistence records and SwiftUI controls.
struct UserProfileDraft: Equatable, Sendable {
    var nickname: String
    var preferredAddress: String
    var relationshipPace: UserRelationshipPace
    var interests: String
    var avatarData: Data?
    var removesAvatar: Bool

    init(profile: EverlyUserProfile, avatarData: Data? = nil) {
        nickname = profile.nickname
        preferredAddress = profile.preferredAddress
        relationshipPace = UserRelationshipPace.resolved(from: profile.relationshipPace)
        interests = profile.interests
        self.avatarData = avatarData
        removesAvatar = false
    }
}

struct EverlyAppSettings: Identifiable, Codable, Hashable, Sendable {
    static let singletonID = "app-settings"

    var id: String
    var autoplayVoice: Bool
    var showsTranscription: Bool
    var downloadsOnCellular: Bool
    var locationEnabled: Bool
    var weatherEnabled: Bool
    var calendarEnabled: Bool
    var healthEnabled: Bool
    var updatedAt: Date

    static var defaults: EverlyAppSettings {
        EverlyAppSettings(
            id: singletonID,
            autoplayVoice: false,
            showsTranscription: true,
            downloadsOnCellular: false,
            locationEnabled: false,
            weatherEnabled: false,
            calendarEnabled: false,
            healthEnabled: false,
            updatedAt: .now
        )
    }
}
