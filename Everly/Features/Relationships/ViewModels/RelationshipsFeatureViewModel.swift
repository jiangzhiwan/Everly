import Foundation
import Observation

enum RelationshipFilter: String, CaseIterable, Hashable, Identifiable {
    case all = "全部"
    case close = "亲密"
    case friends = "朋友"

    var id: Self { self }

    var title: String { AppLocalization.string(rawValue) }
}

@MainActor
@Observable
final class RelationshipsFeatureViewModel {
    private let characterRepository: any CharacterRepository
    private let memoryRepository: any MemoryRepository
    private let confirmedRelationships: any ConfirmedRelationshipRepository
    private let onInteractionChange: @MainActor (String) -> Void
    private var adultCharacterIDs: Set<String> = []

    private(set) var people: [PersonSummary] = []
    private(set) var relationshipStates: [String: ConfirmedRelationship] = [:]
    private(set) var pendingProposals: [String: RelationshipProposal] = [:]
    private(set) var relationshipEvents: [String: [RelationshipEvent]] = [:]
    private(set) var growthDetails: GrowthDetails?
    private(set) var chatGrowth: ChatGrowth?
    private(set) var groups: [EverlyRelationshipGroup] = []
    private(set) var loadState: FeatureLoadState = .idle
    private(set) var operationError: String?

    struct GrowthDetails {
        let characterID: String
        let stage: RelationshipGrowthStage
        let firstConfirmationDate: Date?
        let experiences: [SharedRelationshipExperience]
    }

    struct ChatGrowth {
        let characterID: String
        let stage: RelationshipGrowthStage
        let anniversary: Date?
        let experiences: [SharedRelationshipExperience]
    }

    /// Loads only the display fields needed by the visible direct conversation.
    func loadChatGrowth(characterID: String?) {
        guard let characterID else {
            chatGrowth = nil
            return
        }
        do {
            chatGrowth = try ChatGrowth(
                characterID: characterID,
                stage: confirmedRelationships.growthStage(characterID: characterID),
                anniversary: confirmedRelationships.firstConfirmationDate(characterID: characterID),
                experiences: confirmedRelationships.sharedExperiences(characterID: characterID)
            )
        } catch {
            // A failed read omits the optional header fields.
            chatGrowth = nil
        }
    }

    func loadGrowthDetails(characterID: String) {
        do {
            growthDetails = try GrowthDetails(
                characterID: characterID,
                stage: confirmedRelationships.growthStage(characterID: characterID),
                firstConfirmationDate: confirmedRelationships.firstConfirmationDate(characterID: characterID),
                experiences: confirmedRelationships.sharedExperiences(characterID: characterID)
            )
        } catch {
            growthDetails = nil
            operationError = EverlyError.persistenceFailed.localizedDescription
        }
    }

    /// Growth history stays bounded on screen; the repository holds the full ledger.
    private static let visibleEventLimit = 20

    init(
        characterRepository: any CharacterRepository,
        memoryRepository: any MemoryRepository,
        confirmedRelationships: any ConfirmedRelationshipRepository,
        onInteractionChange: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.characterRepository = characterRepository
        self.memoryRepository = memoryRepository
        self.confirmedRelationships = confirmedRelationships
        self.onInteractionChange = onInteractionChange
    }

    func load() {
        loadState = .loading
        do {
            let characters = try characterRepository.fetchCharacters(includeArchived: false)
            let states = try characters.map { try confirmedRelationships.state(characterID: $0.id) }
            let groups = try memoryRepository.fetchGroups()
            relationshipStates = Dictionary(uniqueKeysWithValues: states.map { ($0.characterID, $0) })
            adultCharacterIDs = Set(characters.filter { $0.identity?.isAdult == true }.map(\.id))
            people = characters.map { DomainPresentationMapper.person(from: $0, relationship: nil) }
            self.groups = groups
            loadState = .loaded
            refreshRelationshipDetails(for: characters.map(\.id))
        } catch {
            loadState = .failed(EverlyError.persistenceFailed.localizedDescription)
        }
    }

    /// Loads proposals and recent events for the given characters; read failures
    /// leave the previous snapshot untouched instead of faking an empty ledger.
    private func refreshRelationshipDetails(for characterIDs: [String]) {
        var proposals: [String: RelationshipProposal] = [:]
        var events: [String: [RelationshipEvent]] = [:]
        for characterID in characterIDs {
            if let pending = try? confirmedRelationships.pendingProposal(characterID: characterID) {
                proposals[characterID] = pending
            }
            if let recent = try? confirmedRelationships.recentEvents(
                characterID: characterID, limit: Self.visibleEventLimit
            ) {
                events[characterID] = recent
            }
        }
        pendingProposals = proposals
        relationshipEvents = events
    }

    private func reloadState(characterID: String) {
        do {
            relationshipStates[characterID] = try confirmedRelationships.state(characterID: characterID)
            pendingProposals[characterID] = try confirmedRelationships.pendingProposal(characterID: characterID)
            relationshipEvents[characterID] = try confirmedRelationships.recentEvents(
                characterID: characterID, limit: Self.visibleEventLimit
            )
            loadGrowthDetails(characterID: characterID)
        } catch {
            operationError = EverlyError.persistenceFailed.localizedDescription
        }
    }

    // MARK: - Relationship transitions (storage rules already verified; the UI now exposes them)

    func proposeUpgrade(characterID: String, to target: RelationshipKind) -> Bool {
        apply(.propose(id: UUID(), kind: target, by: .user), characterID: characterID)
    }

    func respondToProposal(characterID: String, accept: Bool) -> Bool {
        guard let proposal = pendingProposals[characterID] else {
            operationError = AppLocalization.string("该提议已失效。")
            return false
        }
        return apply(.respond(proposalID: proposal.id, accept: accept, by: .user), characterID: characterID)
    }

    func withdrawProposal(characterID: String) -> Bool {
        guard let proposal = pendingProposals[characterID] else {
            operationError = AppLocalization.string("该提议已失效。")
            return false
        }
        return apply(.withdraw(proposalID: proposal.id, by: .user), characterID: characterID)
    }

    func reduceRelationship(characterID: String, to target: RelationshipKind?) -> Bool {
        apply(.userControl(.reduce(to: target)), characterID: characterID)
    }

    func pauseRelationship(characterID: String) -> Bool {
        apply(.userControl(.pause), characterID: characterID)
    }

    func resumeRelationship(characterID: String) -> Bool {
        apply(.userControl(.resume), characterID: characterID)
    }

    func endRelationship(characterID: String) -> Bool {
        apply(.userControl(.end), characterID: characterID)
    }

    func clearOperationError() {
        operationError = nil
    }

    // MARK: - Labels and legal targets for the detail page

    func kindLabel(_ kind: RelationshipKind) -> String {
        let key: String
        switch kind {
        case .friend: key = "朋友"
        case .confidant: key = "知己"
        case .ambiguous: key = "暧昧对象"
        case .lover: key = "恋人"
        case .partner: key = "伴侣"
        case .family: key = "家人"
        }
        return AppLocalization.string(key)
    }

    /// A direct chat may display the user's current relationship with its own participant.
    func chatRelationshipLabel(characterID: String) -> String? {
        guard let state = relationshipStates[characterID] else { return nil }
        switch state.availability {
        case .paused: return AppLocalization.string("关系已暂停")
        case .ended: return AppLocalization.string("关系已结束")
        case .active:
            return state.kind.map(kindLabel) ?? AppLocalization.string("尚未确认关系")
        }
    }

    /// The repository rechecks the adult identity for romantic transitions.
    func allowedUpgradeTargets(characterID: String) -> [RelationshipKind] {
        RelationshipKind.allCases.filter {
            $0 != relationshipStates[characterID]?.kind && allowsTarget($0, characterID: characterID)
        }
    }

    func allowedReductionTargets(characterID: String) -> [RelationshipKind] {
        guard let kind = relationshipStates[characterID]?.kind else { return [] }
        return RelationshipKind.allCases.filter { kind.canReduce(to: $0) && allowsTarget($0, characterID: characterID) }
    }

    private func allowsTarget(_ kind: RelationshipKind, characterID: String) -> Bool {
        !kind.requiresAdultCharacter || adultCharacterIDs.contains(characterID)
    }

    private func apply(_ command: RelationshipCommand, characterID: String) -> Bool {
        do {
            let previous = try confirmedRelationships.state(characterID: characterID)
            let state = try confirmedRelationships.apply(command, characterID: characterID, at: .now)
            if previous.kind != state.kind || previous.availability != state.availability {
                onInteractionChange(characterID)
            }
            reloadState(characterID: characterID)
            return true
        } catch let error as RelationshipTransitionError {
            operationError = Self.userMessage(for: error)
            return false
        } catch CharacterDefinitionError.adultAgeRequired {
            operationError = CharacterDefinitionError.adultAgeRequired.localizedDescription
            return false
        } catch {
            operationError = EverlyError.persistenceFailed.localizedDescription
            return false
        }
    }

    private static func userMessage(for error: RelationshipTransitionError) -> String {
        switch error {
        case .pendingProposal:
            AppLocalization.string("已有待确认的提议，请先处理。")
        case .noChange:
            AppLocalization.string("关系已经是这个状态。")
        case .invalidReduction:
            AppLocalization.string("不能降到这个关系类型。")
        case .inactive:
            AppLocalization.string("关系当前不可调整。")
        case .repeatedRejectedProposal:
            AppLocalization.string("对方已拒绝过这类提议，改由你发起或先沟通。")
        case .staleCommand, .staleProposal, .wrongParty:
            AppLocalization.string("操作已过期，请重试。")
        }
    }

    func person(id: String) -> PersonSummary? {
        people.first { $0.id == id }
    }

    func confirmedLabel(characterID: String) -> String? {
        guard let state = relationshipStates[characterID] else { return nil }
        switch state.availability {
        case .paused: return AppLocalization.string("关系已暂停")
        case .ended: return AppLocalization.string("关系已结束")
        case .active: break
        }
        let key: String
        switch state.kind {
        case .friend: key = "朋友"
        case .confidant: key = "知己"
        case .ambiguous: key = "暧昧对象"
        case .lover: key = "恋人"
        case .partner: key = "伴侣"
        case .family: key = "家人"
        case nil: key = "尚未确认关系"
        }
        return AppLocalization.string(key)
    }

    func filteredPeople(
        searchText: String,
        relationshipFilter: RelationshipFilter,
        groupID: String?
    ) -> [PersonSummary] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let groupCharacterIDs: Set<String>?
        if let groupID {
            guard let group = groups.first(where: { $0.id == groupID }) else { return [] }
            groupCharacterIDs = Set(group.characterIDs)
        } else {
            groupCharacterIDs = nil
        }

        return people.filter { person in
            let state = relationshipStates[person.id]
            let activeKind = state?.availability == .active ? state?.kind : nil
            let matchesRelationship: Bool
            switch relationshipFilter {
            case .all:
                matchesRelationship = true
            case .close:
                matchesRelationship = state?.isClose == true
            case .friends:
                matchesRelationship = activeKind == .friend
            }
            let matchesSearch = keyword.isEmpty
                || person.name.localizedCaseInsensitiveContains(keyword)
                || person.status.localizedCaseInsensitiveContains(keyword)
            let matchesGroup = groupCharacterIDs?.contains(person.id) ?? true
            return matchesRelationship && matchesSearch && matchesGroup
        }
    }

    @discardableResult
    func saveGroup(
        id: String? = nil,
        title: String,
        characterIDs: Set<String>
    ) throws -> EverlyRelationshipGroup {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw EverlyError.invalidInput(AppLocalization.string("请输入分组名称。"))
        }

        do {
            let characters = try characterRepository.fetchCharacters(includeArchived: false)
            let normalizedCharacterIDs = characters.map(\.id).filter(characterIDs.contains)
            let now = Date.now
            let group: EverlyRelationshipGroup
            if let id {
                guard let existing = groups.first(where: { $0.id == id }) else {
                    throw EverlyError.itemNotFound
                }
                group = EverlyRelationshipGroup(
                    id: existing.id,
                    title: trimmedTitle,
                    characterIDs: normalizedCharacterIDs,
                    createdAt: existing.createdAt,
                    updatedAt: now
                )
            } else {
                group = EverlyRelationshipGroup(
                    id: "relationship-group-\(UUID().uuidString)",
                    title: trimmedTitle,
                    characterIDs: normalizedCharacterIDs,
                    createdAt: now,
                    updatedAt: now
                )
            }
            try memoryRepository.save(group)
            groups = try memoryRepository.fetchGroups()
            return group
        } catch let error as EverlyError {
            throw error
        } catch {
            throw EverlyError.persistenceFailed
        }
    }

    func deleteGroup(id: String) throws {
        guard groups.contains(where: { $0.id == id }) else {
            throw EverlyError.itemNotFound
        }
        do {
            try memoryRepository.deleteGroup(id: id)
            groups = try memoryRepository.fetchGroups()
        } catch {
            throw EverlyError.persistenceFailed
        }
    }

}
