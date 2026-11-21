import Foundation

enum RelationshipKind: String, Codable, CaseIterable, Sendable {
    case friend, confidant, ambiguous, lover, partner, family

    var requiresAdultCharacter: Bool {
        switch self {
        case .ambiguous, .lover, .partner: true
        case .friend, .confidant, .family: false
        }
    }

    /// Family is not a rung on the romantic progression.
    func canReduce(to target: Self?) -> Bool {
        guard let target else { return true }
        switch (self, target) {
        case (.confidant, .friend), (.ambiguous, .friend), (.ambiguous, .confidant),
             (.lover, .ambiguous), (.lover, .friend), (.lover, .confidant),
             (.partner, .lover), (.partner, .ambiguous), (.partner, .friend), (.partner, .confidant),
             (.family, .friend):
            return true
        default:
            return false
        }
    }
}

enum RelationshipAvailability: String, Codable, Sendable {
    case active, paused, ended
}

enum RelationshipParty: String, Codable, Sendable {
    case user, character
}

struct ConfirmedRelationship: Equatable, Codable, Sendable {
    let characterID: String
    var kind: RelationshipKind?
    var availability: RelationshipAvailability
    let createdAt: Date
    var updatedAt: Date

    var isClose: Bool {
        guard availability == .active else { return false }
        switch kind {
        case .confidant, .ambiguous, .lover, .partner, .family: return true
        case .friend, nil: return false
        }
    }
}

struct RelationshipProposal: Equatable, Codable, Sendable {
    enum Status: String, Codable, Sendable { case pending, accepted, rejected, withdrawn }

    let id: UUID
    let characterID: String
    let initiatedBy: RelationshipParty
    let target: RelationshipKind
    var status: Status
    let createdAt: Date
    var updatedAt: Date
}

struct RelationshipEvent: Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case proposed, confirmed, rejected, withdrawn, reduced, paused, resumed, ended
    }

    let id: UUID
    let characterID: String
    let kind: Kind
    let actor: RelationshipParty
    let proposalID: UUID?
    let relationshipKind: RelationshipKind?
    let occurredAt: Date
}

enum RelationshipCommand: Sendable {
    case propose(id: UUID, kind: RelationshipKind, by: RelationshipParty)
    case respond(proposalID: UUID, accept: Bool, by: RelationshipParty)
    case withdraw(proposalID: UUID, by: RelationshipParty)
    case userControl(UserControl)

    enum UserControl: Sendable {
        case reduce(to: RelationshipKind?), pause, resume, end
    }
}

enum RelationshipTransitionError: Error, Equatable {
    case inactive, pendingProposal, staleProposal, wrongParty, noChange, invalidReduction
    case staleCommand, repeatedRejectedProposal
}

struct RelationshipMutation: Sendable {
    let state: ConfirmedRelationship
    let proposal: RelationshipProposal?
    let event: RelationshipEvent
}

enum ConfirmedRelationshipRules {
    /// A proposal represents the sender's consent only; the other party must explicitly accept.
    static func apply(
        _ command: RelationshipCommand,
        to current: ConfirmedRelationship,
        pending: RelationshipProposal?,
        blockedCharacterTargets: Set<RelationshipKind>,
        at now: Date
    ) throws -> RelationshipMutation {
        guard now.timeIntervalSinceReferenceDate.isFinite,
              now >= current.updatedAt else { throw RelationshipTransitionError.staleCommand }
        var state = current
        state.updatedAt = now
        var proposal: RelationshipProposal?
        var eventKind: RelationshipEvent.Kind
        var eventTarget: RelationshipKind?
        var eventActor: RelationshipParty

        switch command {
        case let .propose(id, target, actor):
            guard current.availability == .active else { throw RelationshipTransitionError.inactive }
            guard pending == nil else { throw RelationshipTransitionError.pendingProposal }
            guard target != current.kind else { throw RelationshipTransitionError.noChange }
            if actor == .character, blockedCharacterTargets.contains(target) {
                throw RelationshipTransitionError.repeatedRejectedProposal
            }
            proposal = RelationshipProposal(
                id: id, characterID: current.characterID, initiatedBy: actor,
                target: target, status: .pending, createdAt: now, updatedAt: now
            )
            eventKind = .proposed
            eventTarget = target
            eventActor = actor
        case let .respond(id, accept, actor):
            guard current.availability == .active else { throw RelationshipTransitionError.inactive }
            guard var open = pending, open.id == id else { throw RelationshipTransitionError.staleProposal }
            guard actor != open.initiatedBy else { throw RelationshipTransitionError.wrongParty }
            if accept { state.kind = open.target }
            open.status = accept ? .accepted : .rejected
            open.updatedAt = now
            proposal = open
            eventKind = accept ? .confirmed : .rejected
            eventTarget = open.target
            eventActor = actor
        case let .withdraw(id, actor):
            guard var open = pending, open.id == id else { throw RelationshipTransitionError.staleProposal }
            guard actor == open.initiatedBy else { throw RelationshipTransitionError.wrongParty }
            open.status = .withdrawn
            open.updatedAt = now
            proposal = open
            eventKind = .withdrawn
            eventTarget = open.target
            eventActor = actor
        case let .userControl(control):
            eventActor = .user
            switch control {
            case let .reduce(target):
                guard current.availability != .ended else { throw RelationshipTransitionError.inactive }
                guard let kind = current.kind, kind.canReduce(to: target) else {
                    throw RelationshipTransitionError.invalidReduction
                }
                state.kind = target
                eventKind = .reduced
            case .pause:
                guard current.availability == .active else { throw RelationshipTransitionError.inactive }
                state.availability = .paused
                eventKind = .paused
            case .resume:
                guard current.availability == .paused else { throw RelationshipTransitionError.inactive }
                state.availability = .active
                eventKind = .resumed
            case .end:
                guard current.availability != .ended else { throw RelationshipTransitionError.noChange }
                state.availability = .ended
                state.kind = nil
                eventKind = .ended
            }
            if var open = pending {
                open.status = .withdrawn
                open.updatedAt = now
                proposal = open
            }
            eventTarget = state.kind
        }

        return RelationshipMutation(state: state, proposal: proposal, event: RelationshipEvent(
            id: UUID(), characterID: state.characterID, kind: eventKind, actor: eventActor,
            proposalID: proposal?.id, relationshipKind: eventTarget, occurredAt: now
        ))
    }
}
