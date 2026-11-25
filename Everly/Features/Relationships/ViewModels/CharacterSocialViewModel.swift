import Foundation
import Observation

@MainActor
@Observable
final class CharacterSocialViewModel {
    struct Entry: Identifiable {
        let bond: CharacterSocialBond
        let peerName: String
        let events: [CharacterSocialEvent]
        var id: String { bond.id }
    }

    struct Candidate: Identifiable {
        let id: String
        let name: String
    }

    private let characters: any CharacterRepository
    private let activity: any CharacterActivityRepository
    private let groups: any SocialGroupRepository
    var hasGroupChatAccess: @MainActor () -> Bool = { true }

    private(set) var entries: [Entry] = []
    private(set) var candidates: [Candidate] = []
    private(set) var errorMessage: String?

    init(
        characters: any CharacterRepository, activity: any CharacterActivityRepository, groups: any SocialGroupRepository
    ) {
        self.characters = characters
        self.activity = activity
        self.groups = groups
    }

    func prepareGroup(for event: CharacterSocialEvent) -> SocialGroupDraft? {
        guard hasGroupChatAccess() else {
            errorMessage = SubscriptionFeature.groupChat.localizedDescription
            return nil
        }
        do {
            let draft = try groups.prepare(bondID: event.bondID, eventID: event.id)
            errorMessage = nil
            return draft
        } catch {
            errorMessage = AppLocalization.string("这条社交记录目前不可用。")
            return nil
        }
    }

    func acceptGroup(_ draft: SocialGroupDraft, userName: String) -> String? {
        guard hasGroupChatAccess() else {
            errorMessage = SubscriptionFeature.groupChat.localizedDescription
            return nil
        }
        do {
            let group = try groups.accept(draft, userName: userName, at: .now)
            errorMessage = nil
            return group
        } catch let error as EverlyError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = EverlyError.persistenceFailed.localizedDescription
        }
        return nil
    }

    func load(characterID: String) {
        do {
            try refresh(characterID: characterID)
            errorMessage = nil
        } catch {
            entries = []
            candidates = []
            errorMessage = EverlyError.persistenceFailed.localizedDescription
        }
    }

    func introduce(characterID: String, peerID: String, kind: CharacterSocialBond.Kind) -> Bool {
        let date = Date.now
        let participants = [characterID, peerID].sorted()
        guard characterID != peerID else { return false }
        let first = participants[0]
        let second = participants[1]
        let id = CharacterSocialBond.id(for: first, b: second)
        let bond = CharacterSocialBond(
            id: id, firstCharacterID: first, secondCharacterID: second,
            kind: kind, createdAt: date, updatedAt: date
        )
        let event = CharacterSocialEvent(
            id: CharacterSocialEvent.introductionID(for: id), bondID: id, participantIDs: participants,
            kind: .interaction, title: AppLocalization.string("初次认识"), summary: "",
            occurredAt: date, createdAt: date, updatedAt: date
        )
        do {
            try activity.recordIntroduction(bond, event: event)
            try refresh(characterID: characterID)
            errorMessage = nil
            return true
        } catch let error as EverlyError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = EverlyError.persistenceFailed.localizedDescription
        }
        return false
    }

    func recordActivity(
        _ kind: CharacterSocialEvent.Kind, bond: CharacterSocialBond, characterID: String
    ) {
        let date = Date.now
        let event = CharacterSocialEvent(
            id: UUID().uuidString, bondID: bond.id,
            participantIDs: [bond.firstCharacterID, bond.secondCharacterID],
            kind: kind, title: AppLocalization.string(kind.titleKey), summary: "",
            occurredAt: date, createdAt: date, updatedAt: date
        )
        do {
            try activity.recordSocialActivity(event)
            try refresh(characterID: characterID)
            errorMessage = nil
        } catch let error as EverlyError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = EverlyError.persistenceFailed.localizedDescription
        }
    }

    private func refresh(characterID: String) throws {
        let all = try characters.fetchCharacters(includeArchived: false)
        let names = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.name) })
        let bonds = try activity.socialBonds(characterID: characterID)
            .sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
        var connected = Set<String>()
        entries = try bonds.compactMap { bond in
            let peerID = bond.firstCharacterID == characterID ? bond.secondCharacterID : bond.firstCharacterID
            guard let peerName = names[peerID] else { return nil }
            connected.insert(peerID)
            return Entry(bond: bond, peerName: peerName, events: try activity.socialEvents(bondID: bond.id, limit: 5))
        }
        candidates = all.filter { $0.id != characterID && !connected.contains($0.id) }
            .map { Candidate(id: $0.id, name: $0.name) }
    }
}
