import Observation

@MainActor
@Observable
final class KeepsakesFeatureViewModel {
    private let chat: any ChatKeepsakeRepository
    private let characters: any CharacterRepository
    private let relationships: any ConfirmedRelationshipRepository
    private let presentMessages: ([EverlyMessage]) -> [ChatMessage]
    private var bookmarks: [ChatKeepsakeItem] = []
    private var relationshipItems: [KeepsakesTimelineItem] = []
    private(set) var loadState: FeatureLoadState = .idle

    init(
        chat: any ChatKeepsakeRepository,
        characters: any CharacterRepository,
        relationships: any ConfirmedRelationshipRepository,
        presentMessages: @escaping ([EverlyMessage]) -> [ChatMessage]
    ) {
        self.chat = chat
        self.characters = characters
        self.relationships = relationships
        self.presentMessages = presentMessages
    }

    func load() {
        loadState = .loading
        var failed = false
        do {
            let sources = try chat.list()
            let messages = presentMessages(sources.map(\.message))
            bookmarks = zip(sources, messages).map { source, message in
                ChatKeepsakeItem(source: source.source, conversationTitle: source.conversationTitle, message: message)
            }
        } catch {
            bookmarks = []
            failed = true
        }

        do {
            let roles = try characters.fetchCharacters(includeArchived: true)
            relationshipItems = try roles.flatMap { role in
                var items = try relationships.sharedExperiences(characterID: role.id).map {
                    KeepsakesTimelineItem.experience(characterName: role.name, $0)
                }
                if let date = try relationships.firstConfirmationDate(characterID: role.id) {
                    items.append(.anniversary(characterID: role.id, characterName: role.name, confirmedAt: date))
                }
                return items
            }
        } catch {
            relationshipItems = []
            failed = true
        }
        loadState = failed ? .failed(EverlyError.persistenceFailed.localizedDescription) : .loaded
    }

    func timeline(moments: [MomentSummary]) -> [KeepsakesTimelineItem] {
        KeepsakesTimelineItem.timeline(chat: bookmarks, moments: moments, relationshipItems: relationshipItems)
    }
}
