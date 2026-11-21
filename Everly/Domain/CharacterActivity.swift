import Foundation

/// One character's current affective state. Owned by the character; other
/// characters and the user never read another relationship's private emotion.
struct CharacterEmotion: Equatable, Codable, Sendable {
    enum Valence: String, Codable, CaseIterable, Sendable {
        case positive, neutral, negative
    }

    /// Stable id for upserts: one character holds exactly one current state.
    var characterID: String
    var moodKey: String
    var valence: Valence
    /// Short, bounded reason that later feeds prompts; never a full conversation.
    var summary: String
    var updatedAt: Date
}

/// One event in a character's own life, sourced from schedules, social life,
/// or generated activity. Feeds moments, proactive messages and memories.
struct CharacterLifeEvent: Identifiable, Equatable, Codable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case daily, milestone, social, health, work, travel
    }

    let id: String
    let characterID: String
    var kind: Kind
    /// Bounded human-readable description; the authoritative narrative lives
    /// in memories, not here.
    var title: String
    var summary: String
    /// Optional user-facing moment or message that already recorded this event.
    var sourceMomentID: String?
    var occurredAt: Date
    var createdAt: Date
    var updatedAt: Date
}

/// A non-romantic bond between two characters. The AI has no romance with
/// itself; these bonds never feed romantic relationship state.
struct CharacterSocialBond: Identifiable, Equatable, Codable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case friend, colleague, family, rival, collaborator
    }

    /// Deterministic id so both directions resolve to the same bond.
    var id: String
    let firstCharacterID: String
    let secondCharacterID: String
    var kind: Kind
    var createdAt: Date
    var updatedAt: Date

    static func id(for a: String, b: String) -> String {
        let ordered = [a, b].sorted()
        return "social-bond:\(ordered[0].utf8.count):\(ordered[0]):\(ordered[1].utf8.count):\(ordered[1])"
    }
}

/// One event on a character social bond: cooperation, gathering, dispute,
/// reconciliation. Both sides read the same event; private memories stay separate.
struct CharacterSocialEvent: Identifiable, Equatable, Codable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case interaction, cooperation, gathering, dispute, reconciliation
        case groupInvitation = "group_invitation"

        static let activities: [Self] = [.interaction, .cooperation, .gathering, .dispute, .reconciliation]
    }

    let id: String

    static func introductionID(for bondID: String) -> String { "social-introduction:\(bondID)" }

    static func memoryID(eventID: String, characterID: String) -> String {
        "social-memory:\(characterID.utf8.count):\(characterID):\(eventID)"
    }
    let bondID: String
    let participantIDs: [String]
    var kind: Kind
    var title: String
    var summary: String
    var occurredAt: Date
    var createdAt: Date
    var updatedAt: Date
}

/// A user-visible keepsake: bookmarked message, moment, shared media, or a
/// manually added memory milestone. References source content by stable ID and
/// never deletes it; cancelling a bookmark only removes this record.
struct KeepsakeReference: Identifiable, Equatable, Codable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case moment, message, media, manual
    }

    let id: String
    let characterID: String?
    var kind: Kind
    /// Stable ID of the source content this keepsake displays.
    var sourceID: String
    /// Attachment ID when the keepsake shows media, so file cleanup can keep
    /// the bytes alive while the keepsake exists.
    var mediaAttachmentID: String?
    var note: String
    var createdAt: Date
    var updatedAt: Date
}

/// One bounded usage tally for model calls, tokens, media or automatic tasks.
/// Records what actually happened; no invented prices or balances.
struct ResourceUsageRecord: Identifiable, Equatable, Codable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case chatRequest, imageGeneration, speechRecognition, speechSynthesis, automaticTask
    }

    let id: String
    let characterID: String?
    var kind: Kind
    var requestCount: Int
    var inputTokenCount: Int64
    var outputTokenCount: Int64
    var mediaCount: Int
    /// UTC day key (yyyy-MM-dd) so tallies aggregate by calendar day.
    var dayKey: String
    var createdAt: Date
    var updatedAt: Date
}

enum CharacterActivityLimits {
    static let maximumMoodLength = 64
    static let maximumSummaryLength = 2_000
    static let maximumEventTitleLength = 200
    static let maximumBondCount = 64
    static let maximumSocialEventSummaryLength = 2_000
    static let maximumKeepsakeNoteLength = 500
    static let maximumUsageRecords = 4_096
}

enum CharacterActivityValidation {
    static func validSummary(_ text: String) -> Bool {
        text.count <= CharacterActivityLimits.maximumSummaryLength
    }

    static func validMood(_ emotion: CharacterEmotion) -> Bool {
        emotion.moodKey.count <= CharacterActivityLimits.maximumMoodLength
            && CharacterEmotion.Valence.allCases.contains(emotion.valence)
            && validSummary(emotion.summary)
    }

    static func validLifeEvent(_ event: CharacterLifeEvent) -> Bool {
        !event.characterID.isEmpty
            && event.title.count <= CharacterActivityLimits.maximumEventTitleLength
            && validSummary(event.summary)
    }

    static func validSocialEvent(_ event: CharacterSocialEvent) -> Bool {
        event.participantIDs.count == 2 && Set(event.participantIDs).count == 2
            && event.title.count <= CharacterActivityLimits.maximumEventTitleLength
            && validSummary(event.summary)
    }

    static func validKeepsake(_ keepsake: KeepsakeReference) -> Bool {
        !keepsake.sourceID.isEmpty && keepsake.note.count <= CharacterActivityLimits.maximumKeepsakeNoteLength
    }

    static func validUsage(_ usage: ResourceUsageRecord) -> Bool {
        usage.requestCount >= 0 && usage.inputTokenCount >= 0 && usage.outputTokenCount >= 0
            && usage.mediaCount >= 0 && usage.dayKey.count == 10
    }
}
