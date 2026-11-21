import Foundation

/// All local changes produced by one completed conversation analysis.
struct ConversationInsightMutation: Sendable {
    let memoriesToSave: [EverlyMemory]
    let memoryIDsToDelete: Set<String>
    let digestToSave: ConversationDigest?
    /// Pending upgrade proposal the character may initiate; rules are enforced
    /// at the confirmed-relationship storage boundary.
    var characterProposal: RelationshipKind? = nil
    var growth: ConversationGrowthMutation? = nil
    var memoryProvenance: ConversationMemoryProvenance? = nil

    var isEmpty: Bool {
        memoriesToSave.isEmpty
            && memoryIDsToDelete.isEmpty
            && growth == nil
            && digestToSave == nil
            && characterProposal == nil
    }
}

/// Input for one post-reply summary, memory, and relationship analysis.
struct ConversationInsightAnalysisRequest: Sendable {
    let character: EverlyCharacter
    let existingSummary: String?
    let recentMessages: [EverlyMessage]
    let messagesToSummarize: [EverlyMessage]
    let existingMemories: [EverlyMemory]
    var allowsRelationshipGrowth = false
    /// Current user-confirmed relationship kind, so a model proposal can be
    /// checked against it before the storage boundary sees the command.
    var confirmedRelationshipKind: RelationshipKind? = nil
    var isGroupSummary = false
}

/// A provider-neutral memory mutation proposed by the conversation model.
struct ExtractedMemory: Codable, Equatable, Sendable {
    let existingMemoryID: String?
    let kind: MemoryKind
    let title: String
    let detail: String
    let occurredAt: String?
    /// Optional 0...3 weight; nil keeps the previous value (0 for new entries).
    var importance: Int? = nil

    enum CodingKeys: String, CodingKey {
        case existingMemoryID = "existing_memory_id"
        case kind
        case title
        case detail
        case occurredAt = "occurred_at"
        case importance
    }
}

/// Observed signal and exact user-authored evidence. Only the signal and
/// verified source reference survive the transaction.
struct ExtractedGrowthObservation: Codable, Equatable, Sendable {
    let messageID: String
    let signal: String
    let quote: String

    enum CodingKeys: String, CodingKey {
        case messageID = "message_id"
        case signal, quote
    }
}

struct ConversationGrowthMutation: Sendable {
    static let maximumObservations = 3
    static let maximumQuoteCharacters = 240

    let conversationID: String
    let state: ConfirmedRelationship
    let observations: [ExtractedGrowthObservation]
}

/// Structured output applied locally after a reply has already completed.
struct ConversationInsightResult: Codable, Equatable, Sendable {
    let summary: String?
    let memories: [ExtractedMemory]
    let growthObservations: [ExtractedGrowthObservation]
    let forgetMemoryIDs: [String]
    /// Optional upgrade the character may propose; the user still has to
    /// accept before any relationship change takes effect.
    let proposedRelationshipKind: RelationshipKind?

    enum CodingKeys: String, CodingKey {
        case summary
        case memories
        case growthObservations = "growth_observations"
        case forgetMemoryIDs = "forget_memory_ids"
        case proposedRelationshipKind = "proposed_relationship_kind"
    }

    init(
        summary: String? = nil,
        memories: [ExtractedMemory] = [],
        growthObservations: [ExtractedGrowthObservation] = [],
        forgetMemoryIDs: [String] = [],
        proposedRelationshipKind: RelationshipKind? = nil
    ) {
        self.summary = summary
        self.memories = memories
        self.growthObservations = growthObservations
        self.forgetMemoryIDs = forgetMemoryIDs
        self.proposedRelationshipKind = proposedRelationshipKind
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        memories = try container.decodeIfPresent([ExtractedMemory].self, forKey: .memories) ?? []
        // Malformed optional growth output does not discard summaries and memories.
        growthObservations = (try? container.decode([ExtractedGrowthObservation].self, forKey: .growthObservations)) ?? []
        forgetMemoryIDs = try container.decodeIfPresent([String].self, forKey: .forgetMemoryIDs) ?? []
        // An unknown kind is treated as "no proposal" instead of failing the
        // whole analysis: memory and summary output stays usable.
        proposedRelationshipKind = (try? container.decodeIfPresent(String.self, forKey: .proposedRelationshipKind))
            .flatMap { $0 }
            .flatMap(RelationshipKind.init(rawValue:))
    }
}

protocol ConversationInsightAnalyzing: Sendable {
    func analyze(
        configuration: ModelServiceConfiguration,
        request: ConversationInsightAnalysisRequest
    ) async throws -> ConversationInsightResult
}

@MainActor
protocol ConversationInsightMaintaining: AnyObject {
    func process(conversationID: String, characterID: String) async throws -> Bool
}

struct ConversationMaintenancePolicy: Sendable {
    let summaryTriggerMessageCount: Int
    let retainedRecentMessageCount: Int
    let analysisMessageCount: Int

    static let standard = ConversationMaintenancePolicy(
        summaryTriggerMessageCount: 24,
        retainedRecentMessageCount: 12,
        analysisMessageCount: 8
    )
}
