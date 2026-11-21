import Foundation

/// Allows one introduction or shared activity decision during an eligible foreground pass.
@MainActor
final class SocialAutomationCoordinator {
    private static let minimumActivityInterval: TimeInterval = 24 * 60 * 60
    private let characters: any CharacterRepository
    private let activity: any CharacterActivityRepository
    private let relationships: any ConfirmedRelationshipRepository
    private let preferences: any AutomationPreferencesStoring
    private let configurations: any ModelConfigurationRepository
    private let work: any LocalWorkTracking
    private let budget: AutomationBudget
    private let client: any ChatCompletionStreaming
    private let logger = SafeLogger(category: "SocialAutomation")
    private var task: Task<Bool, Never>?

    init(
        characters: any CharacterRepository, activity: any CharacterActivityRepository,
        relationships: any ConfirmedRelationshipRepository, preferences: any AutomationPreferencesStoring,
        configurations: any ModelConfigurationRepository, work: any LocalWorkTracking,
        budget: AutomationBudget, client: any ChatCompletionStreaming
    ) {
        self.characters = characters
        self.activity = activity
        self.relationships = relationships
        self.preferences = preferences
        self.configurations = configurations
        self.work = work
        self.budget = budget
        self.client = client
    }

    func supplement(at date: Date, passID: UUID) async -> Bool {
        guard task == nil, !Task.isCancelled,
              budget.allows(.socialIntroduction) || budget.allows(.socialActivity) else { return false }
        let task = Task { [weak self] in
            guard let self else { return false }
            return await self.run(at: date, passID: passID)
        }
        self.task = task
        defer { self.task = nil }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    func cancel() { task?.cancel() }

    private func run(at date: Date, passID: UUID) async -> Bool {
        do {
            let authorized = preferences.read().autonomousSocialCharacterIDs
            let eligible = try characters.fetchCharacters(includeArchived: false)
                .filter { authorized.contains($0.id) }
                .filter { try relationships.state(characterID: $0.id).availability == .active }
                .sorted { $0.id < $1.id }
            guard eligible.count >= 2 else { return false }
            let resolver = ModelConfigurationResolver(configurations: try configurations.fetchConfigurations())
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            let day = calendar.startOfDay(for: date)
            if budget.allows(.socialIntroduction) {
                for (index, first) in eligible.dropLast().enumerated() {
                    try Task.checkCancellation()
                    let existing = Set(try activity.socialBonds(characterID: first.id).map(\.id))
                    guard let second = eligible.dropFirst(index + 1).first(where: {
                        !existing.contains(CharacterSocialBond.id(for: first.id, b: $0.id))
                    }) else { continue }
                    let configuration = try resolver.configuration(
                        for: .chat, characterChatModelOverride: first.chatModelOverride
                    )
                    let occurrence = LocalWorkOccurrence(kind: .socialIntroduction, scopeID: first.id, dueAt: day)
                    guard case .acquired(let lease) = try work.claim(occurrence, at: date) else { continue }
                    return try await introduce(
                        first, to: second, lease: lease, date: date, passID: passID, configuration: configuration
                    )
                }
            }
            if budget.allows(.socialActivity) {
                return try await supplementActivity(eligible: eligible, date: date, day: day, passID: passID, resolver: resolver)
            }
        } catch is CancellationError {
            return false
        } catch {
            logger.error("Unable to process autonomous social work")
        }
        return false
    }

    private func supplementActivity(
        eligible: [EverlyCharacter], date: Date, day: Date, passID: UUID, resolver: ModelConfigurationResolver
    ) async throws -> Bool {
        let participants = Dictionary(uniqueKeysWithValues: eligible.map { ($0.id, $0) })
        var bonds: [CharacterSocialBond] = []
        for role in eligible {
            let roleBonds = try activity.socialBonds(characterID: role.id)
            bonds.append(contentsOf: roleBonds.filter { $0.firstCharacterID == role.id })
        }
        bonds.sort {
            $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt < $1.updatedAt
        }
        for bond in bonds {
            try Task.checkCancellation()
            guard date.timeIntervalSince(bond.updatedAt) >= Self.minimumActivityInterval,
                  let first = participants[bond.firstCharacterID],
                  let second = participants[bond.secondCharacterID] else { continue }
            let latestKind = try activity.socialEvents(bondID: bond.id, limit: 1).first?.kind
            let configuration = try resolver.configuration(for: .chat, characterChatModelOverride: first.chatModelOverride)
            let occurrence = LocalWorkOccurrence(kind: .socialActivity, scopeID: bond.id, dueAt: day)
            guard case .acquired(let lease) = try work.claim(occurrence, at: date) else { continue }
            return try await createActivity(
                on: bond, between: first, and: second, after: latestKind,
                lease: lease, date: date, passID: passID, configuration: configuration
            )
        }
        return false
    }

    private func createActivity(
        on bond: CharacterSocialBond, between first: EverlyCharacter, and second: EverlyCharacter,
        after latestKind: CharacterSocialEvent.Kind?, lease: LocalWorkLease, date: Date,
        passID: UUID, configuration: ModelServiceConfiguration
    ) async throws -> Bool {
        guard let permit = budget.acquire(for: .socialActivity, passID: passID) else {
            try work.interrupt(lease, reason: .pause, at: date)
            return false
        }
        defer { budget.release(permit) }
        do {
            var allowed: [CharacterSocialEvent.Kind] = latestKind == .dispute
                ? [.reconciliation] : [.interaction, .cooperation, .gathering, .dispute]
            if latestKind != .dispute, latestKind != .groupInvitation { allowed.append(.groupInvitation) }
            let options = allowed.map(\.rawValue).joined(separator: ", ")
            let choice = try await choose(
                first, second, configuration: configuration,
                instruction: """
                Choose a plausible non-romantic activity for two fictional characters.
                Existing relationship: \(bond.kind.rawValue). Latest shared activity: \(latestKind?.rawValue ?? "none").
                The group_invitation option, if listed, asks the user to join a chat with both characters.
                Respect both characters' social boundaries. Return exactly one of \(options), or skip.
                """
            )
            try Task.checkCancellation()
            guard try stillAuthorized(first.id, second.id, for: .socialActivity) else { throw CancellationError() }
            let event: CharacterSocialEvent?
            if choice == "skip" {
                event = nil
            } else {
                guard let kind = CharacterSocialEvent.Kind(rawValue: choice), allowed.contains(kind) else {
                    throw ModelServiceError.invalidResponse
                }
                event = CharacterSocialEvent(
                    id: lease.occurrence.id, bondID: bond.id, participantIDs: [first.id, second.id],
                    kind: kind, title: AppLocalization.string(kind.titleKey), summary: "",
                    occurredAt: date, createdAt: date, updatedAt: date
                )
            }
            try activity.completeAutonomousSocialActivity(lease, event: event, on: bond, at: date)
            return event != nil
        } catch is CancellationError {
            try work.interrupt(lease, reason: .pause, at: date)
            return false
        } catch {
            try work.interrupt(lease, reason: .retry, at: date)
            throw error
        }
    }

    private func stillAuthorized(_ firstID: String, _ secondID: String, for work: AutomationBudget.Work) throws -> Bool {
        let authorized = preferences.read().autonomousSocialCharacterIDs
        return try budget.allows(work) && authorized.contains(firstID) && authorized.contains(secondID)
            && relationships.state(characterID: firstID).availability == .active
            && relationships.state(characterID: secondID).availability == .active
    }

    private func introduce(
        _ first: EverlyCharacter, to second: EverlyCharacter, lease: LocalWorkLease, date: Date,
        passID: UUID, configuration: ModelServiceConfiguration
    ) async throws -> Bool {
        guard let permit = budget.acquire(for: .socialIntroduction, passID: passID) else {
            try work.interrupt(lease, reason: .pause, at: date)
            return false
        }
        defer { budget.release(permit) }
        do {
            let kind = try await chooseKind(first, second, configuration: configuration)
            try Task.checkCancellation()
            guard try stillAuthorized(first.id, second.id, for: .socialIntroduction) else {
                throw CancellationError()
            }
            guard let kind else {
                try activity.completeAutonomousIntroduction(lease, bond: nil, event: nil, at: date)
                return false
            }
            let bondID = CharacterSocialBond.id(for: first.id, b: second.id)
            let bond = CharacterSocialBond(
                id: bondID, firstCharacterID: first.id, secondCharacterID: second.id,
                kind: kind, createdAt: date, updatedAt: date
            )
            let event = CharacterSocialEvent(
                id: CharacterSocialEvent.introductionID(for: bondID), bondID: bondID,
                participantIDs: [first.id, second.id], kind: .interaction, title: AppLocalization.string("初次认识"),
                summary: "", occurredAt: date, createdAt: date, updatedAt: date
            )
            try activity.completeAutonomousIntroduction(lease, bond: bond, event: event, at: date)
            return true
        } catch is CancellationError {
            try work.interrupt(lease, reason: .pause, at: date)
            return false
        } catch {
            try work.interrupt(lease, reason: .retry, at: date)
            throw error
        }
    }

    private func chooseKind(
        _ first: EverlyCharacter, _ second: EverlyCharacter, configuration: ModelServiceConfiguration
    ) async throws -> CharacterSocialBond.Kind? {
        let choice = try await choose(
            first, second, configuration: configuration,
            instruction: """
            Decide whether two fictional characters would naturally meet within their social boundaries.
            Return exactly one of friend, colleague, collaborator, rival, or skip. Use skip if a boundary
            conflicts or an introduction would be forced. Romance and invented family ties are excluded.
            """
        )
        if choice == "skip" { return nil }
        guard let kind = CharacterSocialBond.Kind(rawValue: choice), kind != .family else {
            throw ModelServiceError.invalidResponse
        }
        return kind
    }

    private func choose(
        _ first: EverlyCharacter, _ second: EverlyCharacter, configuration: ModelServiceConfiguration,
        instruction: String
    ) async throws -> String {
        let prompt = [
            ChatCompletionMessage(role: .system, content: instruction),
            ChatCompletionMessage(role: .user, content: [first, second].map { character in
                """
                Name: \(character.name)
                Persona: \(character.persona.prefix(1_000))
                Social boundaries: \((character.identity?.socialRules ?? "").prefix(1_000))
                """
            }.joined(separator: "\n\n"))
        ]
        let maximumDecisionCharacters = 64
        var answer = ""
        for try await delta in client.streamCompletion(configuration: configuration, messages: prompt) {
            try Task.checkCancellation()
            guard delta.count <= maximumDecisionCharacters - answer.count else { throw ModelServiceError.invalidResponse }
            answer += delta
        }
        return answer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
