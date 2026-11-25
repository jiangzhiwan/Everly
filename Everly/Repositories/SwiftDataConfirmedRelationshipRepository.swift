import Foundation
import SwiftData

@MainActor
protocol ConfirmedRelationshipRepository: AnyObject {
    func state(characterID: String) throws -> ConfirmedRelationship
    func pendingProposal(characterID: String) throws -> RelationshipProposal?
    func recentEvents(characterID: String, limit: Int) throws -> [RelationshipEvent]
    func latestEvent(characterID: String, kind: RelationshipEvent.Kind) throws -> RelationshipEvent?
    func growthStage(characterID: String) throws -> RelationshipGrowthStage
    func firstConfirmationDate(characterID: String) throws -> Date?
    func sharedExperiences(characterID: String) throws -> [SharedRelationshipExperience]
    @discardableResult
    func apply(_ command: RelationshipCommand, characterID: String, at date: Date) throws -> ConfirmedRelationship
}

/// Stores formal consent separately from the legacy relationship indicators.
@MainActor
final class SwiftDataConfirmedRelationshipRepository: ConfirmedRelationshipRepository {
    private let context: ModelContext
    // Observe committed changes so in-flight work can cancel immediately.
    var onConfirmedMilestone: ((RelationshipEvent) -> Void)?
    var onInteractionChange: ((String) -> Void)?

    init(context: ModelContext) { self.context = context }

    func state(characterID: String) throws -> ConfirmedRelationship {
        let character = try role(characterID)
        return try stateRecord(characterID)?.value() ?? emptyState(for: character)
    }

    func pendingProposal(characterID: String) throws -> RelationshipProposal? {
        _ = try role(characterID)
        return try openProposal(characterID)?.value()
    }

    func recentEvents(characterID: String, limit: Int) throws -> [RelationshipEvent] {
        guard limit > 0 else { return [] }
        _ = try role(characterID)
        var query = FetchDescriptor<RelationshipEventRecord>(
            predicate: #Predicate { $0.characterID == characterID },
            sortBy: [SortDescriptor(\.occurredAt, order: .reverse), SortDescriptor(\.id)]
        )
        query.fetchLimit = min(limit, 100)
        return try context.fetch(query).map { try $0.value() }
    }

    func latestEvent(characterID: String, kind: RelationshipEvent.Kind) throws -> RelationshipEvent? {
        let kindValue = kind.rawValue
        var query = FetchDescriptor<RelationshipEventRecord>(
            predicate: #Predicate { $0.characterID == characterID && $0.kindRawValue == kindValue },
            sortBy: [SortDescriptor(\.occurredAt, order: .reverse), SortDescriptor(\.id)]
        )
        query.fetchLimit = 1
        return try context.fetch(query).first?.value()
    }

    func growthStage(characterID: String) throws -> RelationshipGrowthStage {
        var latest: [RelationshipGrowthDimension: RelationshipGrowthSignal] = [:]
        for dimension in RelationshipGrowthDimension.allCases {
            let signals = RelationshipGrowthSignal.allCases.filter { $0.dimension == dimension }
            if let row = try RelationshipGrowthRecord.latest(
                characterID: characterID, signals: signals, limit: 1, in: context
            ).first {
                latest[dimension] = RelationshipGrowthSignal(rawValue: row.signalRawValue)
            }
        }
        return RelationshipGrowthStage(latest: latest)
    }

    func firstConfirmationDate(characterID: String) throws -> Date? {
        let confirmed = RelationshipEvent.Kind.confirmed.rawValue
        var query = FetchDescriptor<RelationshipEventRecord>(
            predicate: #Predicate { $0.characterID == characterID && $0.kindRawValue == confirmed },
            sortBy: [SortDescriptor(\.occurredAt), SortDescriptor(\.id)]
        )
        query.fetchLimit = 1
        return try context.fetch(query).first?.value().occurredAt
    }

    func sharedExperiences(characterID: String) throws -> [SharedRelationshipExperience] {
        let visibleLimit = 5
        let previewLength = 180
        return try RelationshipGrowthRecord.latest(
            characterID: characterID, signals: [.sharedMilestone], limit: visibleLimit, in: context
        ).compactMap { observation in
            let messageID = observation.messageID
            let conversationID = observation.conversationID
            guard let chat = try context.fetch(FetchDescriptor<ConversationRecord>(
                predicate: #Predicate { $0.id == conversationID }
            )).first, chat.kindRawValue == EverlyConversationKind.direct.rawValue,
                  chat.participantIDs == [characterID],
                  let message = try context.fetch(FetchDescriptor<MessageRecord>(
                    predicate: #Predicate { $0.id == messageID && $0.conversationID == conversationID }
                  )).first, message.roleRawValue == ChatRole.user.rawValue,
                  message.statusRawValue == MessageStatus.sent.rawValue,
                  message.senderID == EverlyUserProfile.currentUserID else { return nil }
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let excerpt = text.count > previewLength ? String(text.prefix(previewLength)) + "…" : text
            return SharedRelationshipExperience(
                source: ConversationHistoryFocus(conversationID: conversationID, messageID: messageID),
                excerpt: excerpt,
                occurredAt: observation.occurredAt
            )
        }
    }

    @discardableResult
    func apply(_ command: RelationshipCommand, characterID: String, at date: Date) throws -> ConfirmedRelationship {
        let character = try role(characterID)
        if character.isArchived {
            guard case .userControl = command else { throw RelationshipTransitionError.inactive }
        }
        let state = try stateRecord(characterID)
        let open = try openProposal(characterID)
        let previous = try state?.value() ?? emptyState(for: character)
        let pending = try open?.value()
        let romanticTarget: RelationshipKind?
        switch command {
        case .propose(_, let target, _): romanticTarget = target
        case .respond(_, true, _): romanticTarget = pending?.target
        case .userControl(.reduce(let target)): romanticTarget = target
        case .userControl(.resume): romanticTarget = previous.kind
        default: romanticTarget = nil
        }
        if romanticTarget?.requiresAdultCharacter == true {
            guard let identity = try CharacterIdentityRecord.find(characterID: characterID, in: context),
                  try identity.value().isAdult else { throw CharacterDefinitionError.adultAgeRequired }
        }
        var blocked: Set<RelationshipKind> = []
        if case let .propose(id, target, actor) = command {
            var byID = FetchDescriptor<RelationshipProposalRecord>(predicate: #Predicate { $0.id == id })
            byID.fetchLimit = 1
            guard try context.fetch(byID).isEmpty else { throw RelationshipTransitionError.staleProposal }
            if actor == .character, try userRejected(target, characterID: characterID) {
                blocked.insert(target)
            }
        }
        let mutation = try ConfirmedRelationshipRules.apply(
            command, to: previous, pending: pending, blockedCharacterTargets: blocked, at: date
        )
        if let state { state.update(mutation.state) }
        else { context.insert(ConfirmedRelationshipRecord(mutation.state)) }
        if let updated = mutation.proposal {
            if let open { open.update(updated) }
            else { context.insert(RelationshipProposalRecord(updated)) }
        }
        context.insert(RelationshipEventRecord(mutation.event))
        do {
            try context.save()
        } catch {
            context.rollback()
            throw EverlyError.persistenceFailed
        }
        if previous.availability != mutation.state.availability || previous.kind != mutation.state.kind {
            onInteractionChange?(characterID)
        }
        if mutation.event.kind == .confirmed { onConfirmedMilestone?(mutation.event) }
        return mutation.state
    }

    func clear(characterID: String? = nil) throws {
        try RelationshipGrowthRecord.clear(characterID: characterID, in: context)
        let all = characterID == nil
        // Optional selection is bound once so the caller can delete in its existing transaction.
        let id = characterID ?? ""
        try context.fetch(FetchDescriptor<RelationshipEventRecord>(
            predicate: #Predicate { all || $0.characterID == id }
        )).forEach(context.deleteTracked)
        try context.fetch(FetchDescriptor<RelationshipProposalRecord>(
            predicate: #Predicate { all || $0.characterID == id }
        )).forEach(context.deleteTracked)
        try context.fetch(FetchDescriptor<ConfirmedRelationshipRecord>(
            predicate: #Predicate { all || $0.characterID == id }
        )).forEach(context.deleteTracked)
    }

    private func role(_ characterID: String) throws -> CharacterRecord {
        var query = FetchDescriptor<CharacterRecord>(predicate: #Predicate { $0.id == characterID })
        query.fetchLimit = 1
        guard let record = try context.fetch(query).first else { throw EverlyError.itemNotFound }
        return record
    }

    private func stateRecord(_ characterID: String) throws -> ConfirmedRelationshipRecord? {
        var query = FetchDescriptor<ConfirmedRelationshipRecord>(predicate: #Predicate { $0.characterID == characterID })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }

    private func openProposal(_ characterID: String) throws -> RelationshipProposalRecord? {
        let pending = RelationshipProposal.Status.pending.rawValue
        var query = FetchDescriptor<RelationshipProposalRecord>(
            predicate: #Predicate { $0.characterID == characterID && $0.statusRawValue == pending }
        )
        query.fetchLimit = 2
        let results = try context.fetch(query)
        guard results.count <= 1 else { throw EverlyError.persistenceFailed }
        return results.first
    }

    private func userRejected(_ kind: RelationshipKind, characterID: String) throws -> Bool {
        let target = kind.rawValue
        let character = RelationshipParty.character.rawValue
        let rejected = RelationshipProposal.Status.rejected.rawValue
        var query = FetchDescriptor<RelationshipProposalRecord>(predicate: #Predicate {
            $0.characterID == characterID && $0.targetRawValue == target
                && $0.initiatedByRawValue == character && $0.statusRawValue == rejected
        })
        query.fetchLimit = 1
        return try !context.fetch(query).isEmpty
    }

    private func emptyState(for character: CharacterRecord) -> ConfirmedRelationship {
        ConfirmedRelationship(
            characterID: character.id, kind: nil, availability: .active,
            createdAt: character.createdAt, updatedAt: character.createdAt
        )
    }
}
