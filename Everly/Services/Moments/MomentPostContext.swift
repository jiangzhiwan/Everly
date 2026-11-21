import Foundation

/// Limited source material for a post that other characters may read.
struct MomentPostContext: Equatable, Sendable {
    let lifeHighlights: [String]
    let shareableMemories: [String]
    let mood: CharacterEmotion.Valence?
    let socialRoles: [String]

    var promptSummary: String {
        """
        Recent fictional activities: \(lifeHighlights.joined(separator: "; ")).
        Approved memory details: \(shareableMemories.joined(separator: "; ")).
        Current mood: \(mood?.rawValue ?? "unknown").
        Social roles: \(socialRoles.joined(separator: ", ")).
        """
    }
}

@MainActor
struct MomentPostContextProvider {
    private static let maximumItems = 3
    private static let maximumDetailLength = 320
    private static let memoryCandidateLimit = 24
    let activity: any CharacterActivityRepository
    let memory: any MemoryRepository

    func context(for characterID: String, at date: Date) throws -> MomentPostContext {
        let events = try activity.lifeEvents(characterID: characterID, limit: Self.maximumItems)
            .filter { $0.occurredAt <= date && $0.kind == .daily }
        let memories = try memory.searchMemories(
            characterID: characterID, keyword: nil, kinds: [.event, .preference], since: nil, limit: Self.memoryCandidateLimit
        ).filter { $0.visibility == .shareable && $0.conversationID == nil && $0.source == .userEntry }
        let emotion = try activity.emotion(characterID: characterID)
        let roles = Set(try activity.socialBonds(characterID: characterID).map { $0.kind.rawValue })
        return MomentPostContext(
            lifeHighlights: events.map {
                bounded([$0.title, $0.summary].filter { !$0.isEmpty }.joined(separator: ": "))
            },
            shareableMemories: memories.prefix(Self.maximumItems).map { bounded($0.title + ": " + $0.detail) },
            mood: emotion?.valence,
            socialRoles: Array(roles.sorted().prefix(Self.maximumItems))
        )
    }

    private func bounded(_ text: String) -> String { String(text.prefix(Self.maximumDetailLength)) }
}
