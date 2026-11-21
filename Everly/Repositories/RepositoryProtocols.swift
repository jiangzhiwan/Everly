import Foundation

@MainActor
protocol CharacterRepository: AnyObject {
    func fetchCharacters(includeArchived: Bool) throws -> [EverlyCharacter]
    func character(id: String) throws -> EverlyCharacter?
    func lock(characterID: String) throws -> CharacterLock?
    func create(_ character: EverlyCharacter, source: CharacterCreationSource) throws
    func updateActivity(_ character: EverlyCharacter) throws
    func save(_ character: EverlyCharacter) throws
    func setArchived(_ isArchived: Bool, characterID: String) throws
    func deleteCharacter(id: String) throws
}

@MainActor
protocol CharacterDeletionRepository: AnyObject {
    func deleteCharacter(
        id: String,
        cascadeRelatedData: Bool
    ) throws -> CharacterDeletionResult
}

struct CharacterDeletionResult: Equatable, Sendable {
    let mediaRelativePaths: Set<String>
}

@MainActor
protocol ConversationRepository: AnyObject {
    func fetchConversations() throws -> [EverlyConversation]
    func conversation(id: String) throws -> EverlyConversation?
    func save(_ conversation: EverlyConversation) throws
    func deleteConversation(id: String) throws
    func fetchMessages(conversationID: String) throws -> [EverlyMessage]
    /// Returns event metadata only for current, visible messages from the supplied history window.
    func chatEvents(for messages: [EverlyMessage]) throws -> [String: ChatEvent]
    /// Model-facing group history shared with every current participant.
    /// Passing candidate IDs restricts reads to the loaded history window.
    func fetchSharedGroupMessages(conversationID: String, participantIDs: Set<String>, candidateIDs: Set<String>?) throws -> [EverlyMessage]
    func fetchHistoryPage(
        conversationID: String, before cursor: ConversationHistoryCursor?, limit: Int
    ) throws -> ConversationHistoryPage
    func fetchHistory(around focus: ConversationHistoryFocus) throws -> [EverlyMessage]?
    func fetchMessageOverview(conversationID: String, lastReadAt: Date?) throws -> ConversationMessageOverview
    func save(_ message: EverlyMessage) throws
    func deleteMessage(id: String) throws
    func deleteMessages(conversationID: String) throws
    func deleteMessages(conversationID: String, after date: Date) throws
    func fetchDigests(conversationID: String) throws -> [ConversationDigest]
    func save(_ digest: ConversationDigest) throws
    func deleteDigest(id: String) throws
    func deleteDigests(conversationID: String) throws
}

@MainActor
protocol AttachmentRepository: AnyObject {
    func fetchAttachments() throws -> [EverlyAttachment]
    func attachment(id: String) throws -> EverlyAttachment?
    func fetchAttachments(messageID: String) throws -> [EverlyAttachment]
    func fetchAttachments(momentID: String) throws -> [EverlyAttachment]
    func save(_ attachment: EverlyAttachment) throws
    func deleteAttachment(id: String) throws
}

enum ChatContentDeletionScope: Equatable, Sendable {
    case attachments([String])
    case message(conversationID: String, messageID: String)
    case branch(conversationID: String, boundary: Date, includesBoundary: Bool)
    case allMessages(conversationID: String)
    case conversation(String)
}

struct ChatContentDeletionPlan: Equatable, Sendable {
    let scope: ChatContentDeletionScope
    let messageIDs: [String]
    let attachments: [EverlyAttachment]
    let mediaRelativePaths: Set<String>
}

/// Deletes message and attachment records in one SwiftData save transaction.
@MainActor
protocol ChatContentDeletionRepository: AnyObject {
    func makePlan(scope: ChatContentDeletionScope) throws -> ChatContentDeletionPlan
    func apply(_ plan: ChatContentDeletionPlan, updating message: EverlyMessage?) throws
}

/// Commits a media message, its attachments, and conversation activity atomically.
@MainActor
protocol ChatMediaMessageRepository: AnyObject {
    func save(
        message: EverlyMessage,
        attachments: [EverlyAttachment],
        marksRead: Bool
    ) throws -> EverlyConversation

    /// Commits a user-authored event, its source message and photos in one transaction.
    func save(
        event: ChatEvent, message: EverlyMessage, attachments: [EverlyAttachment],
        expectedConversation: EverlyConversation
    ) throws -> EverlyConversation

    /// Attaches one newly stored media record to an existing message atomically.
    func append(attachment: EverlyAttachment, to messageID: String) throws -> EverlyMessage
}

/// Reads file metadata and commits imported documents together with their owning message.
@MainActor
protocol DocumentAttachmentRepository: AnyObject {
    func document(attachmentID: String) throws -> DocumentAttachmentMetadata?
    /// Reads even unparsed metadata only while its owning message is in scope.
    func authorizedDocument(scope: DocumentIndexScope) throws -> DocumentAttachmentMetadata?
    func extraction(attachmentID: String) throws -> DocumentExtraction?
    /// Loads the authorized extraction and the matching derived index, if present.
    func indexSnapshot(scope: DocumentIndexScope) throws -> DocumentIndexSnapshot?
    /// Revalidates the source after off-actor work before using its excerpts.
    func isCurrentIndexSource(_ snapshot: DocumentIndexSnapshot) throws -> Bool
    /// Commits an index only while both the source and previous index revision match.
    func saveIndex(_ payload: Data, for snapshot: DocumentIndexSnapshot) throws
    func save(
        message: EverlyMessage,
        attachments: [EverlyAttachment],
        documents: [DocumentAttachmentMetadata],
        marksRead: Bool
    ) throws -> EverlyConversation
    /// Commits one parsed extraction as derived data, linked to an existing file attachment.
    func save(extraction: DocumentExtraction) throws
}

/// Commits moment media and generated schedules in one SwiftData transaction.
@MainActor
protocol MomentMutationRepository: AnyObject {
    func save(moment: EverlyMoment, attachments: [EverlyAttachment]) throws
    func commit(_ delivery: GeneratedMomentDelivery) throws
    func attachGeneratedImage(_ attachment: EverlyAttachment, to snapshot: EverlyMoment, at date: Date) throws
    func save(_ interaction: MomentInteractionMutation) throws
}

@MainActor
protocol MemoryRepository: AnyObject {
    func fetchMemories(characterID: String?) throws -> [EverlyMemory]
    /// Bounded keyword/kind/date retrieval for one character; results must not
    /// surface internal memories in any browsing UI.
    func searchMemories(
        characterID: String,
        keyword: String?,
        kinds: Set<MemoryKind>?,
        since: Date?,
        limit: Int
    ) throws -> [EverlyMemory]
    func save(_ memory: EverlyMemory) throws
    func deleteMemory(id: String) throws
    func fetchRelationship(characterID: String) throws -> EverlyRelationship?
    func save(_ relationship: EverlyRelationship) throws
    func fetchGroups() throws -> [EverlyRelationshipGroup]
    func save(_ group: EverlyRelationshipGroup) throws
    func deleteGroup(id: String) throws
}

/// Commits one analysis result as a single persistence transaction.
@MainActor
protocol ConversationInsightMutationRepository: AnyObject {
    @discardableResult
    func apply(_ mutation: ConversationInsightMutation) throws -> Bool
}

@MainActor
protocol MomentRepository: AnyObject {
    func fetchMoments() throws -> [EverlyMoment]
    func moment(id: String) throws -> EverlyMoment?
    func save(_ moment: EverlyMoment) throws
    func deleteMoment(id: String) throws
    func fetchComments(momentID: String) throws -> [EverlyMomentComment]
    func save(_ comment: EverlyMomentComment) throws
    func fetchReactions(momentID: String) throws -> [EverlyMomentReaction]
    func save(_ reaction: EverlyMomentReaction) throws
    func deleteReaction(id: String) throws
}

@MainActor
protocol ProfileRepository: AnyObject {
    func fetchProfile() throws -> EverlyUserProfile
    func save(_ profile: EverlyUserProfile) throws
    func fetchSettings() throws -> EverlyAppSettings
    func save(_ settings: EverlyAppSettings) throws
}

@MainActor
protocol ModelConfigurationRepository: AnyObject {
    func fetchConfigurations() throws -> [ModelServiceConfiguration]
    func save(_ configuration: ModelServiceConfiguration) throws
    func deleteConfiguration(capability: ModelCapability) throws
    func deleteAllConfigurations() throws
}

/// Computes and applies bounded local-data deletion plans in one SwiftData transaction.
@MainActor
protocol LocalDataRepository: AnyObject {
    func usageEstimate() throws -> LocalDataUsage
    func referencedMediaPaths() throws -> Set<String>
    func makeDeletionPlan(
        categories: Set<LocalDataCategory>,
        deletesAllBusinessData: Bool
    ) throws -> LocalDataDeletionPlan
    func apply(_ plan: LocalDataDeletionPlan) throws
}
