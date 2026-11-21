import Foundation
import SwiftData

@Model
final class ConfirmedRelationshipRecord {
    @Attribute(.unique) var characterID: String
    var kindRawValue: String?
    var availabilityRawValue: String
    var createdAt: Date
    var updatedAt: Date
    var dataVersion: Int = 1

    init(_ state: ConfirmedRelationship) {
        characterID = state.characterID
        kindRawValue = state.kind?.rawValue
        availabilityRawValue = state.availability.rawValue
        createdAt = state.createdAt
        updatedAt = state.updatedAt
    }

    func update(_ state: ConfirmedRelationship) {
        kindRawValue = state.kind?.rawValue
        availabilityRawValue = state.availability.rawValue
        updatedAt = state.updatedAt
    }

    func value() throws -> ConfirmedRelationship {
        guard dataVersion == 1, let availability = RelationshipAvailability(rawValue: availabilityRawValue) else {
            throw EverlyError.persistenceFailed
        }
        let kind = kindRawValue.flatMap(RelationshipKind.init(rawValue:))
        guard kindRawValue == nil || kind != nil else { throw EverlyError.persistenceFailed }
        return ConfirmedRelationship(
            characterID: characterID, kind: kind, availability: availability, createdAt: createdAt, updatedAt: updatedAt
        )
    }
}

@Model
final class RelationshipProposalRecord {
    @Attribute(.unique) var id: UUID
    var characterID: String
    var initiatedByRawValue: String
    var targetRawValue: String
    var statusRawValue: String
    var createdAt: Date
    var updatedAt: Date
    var dataVersion: Int = 1

    init(_ proposal: RelationshipProposal) {
        id = proposal.id
        characterID = proposal.characterID
        initiatedByRawValue = proposal.initiatedBy.rawValue
        targetRawValue = proposal.target.rawValue
        statusRawValue = proposal.status.rawValue
        createdAt = proposal.createdAt
        updatedAt = proposal.updatedAt
    }

    func update(_ proposal: RelationshipProposal) {
        statusRawValue = proposal.status.rawValue
        updatedAt = proposal.updatedAt
    }

    func value() throws -> RelationshipProposal {
        guard dataVersion == 1, let initiatedBy = RelationshipParty(rawValue: initiatedByRawValue),
              let target = RelationshipKind(rawValue: targetRawValue),
              let status = RelationshipProposal.Status(rawValue: statusRawValue) else {
            throw EverlyError.persistenceFailed
        }
        return RelationshipProposal(
            id: id, characterID: characterID, initiatedBy: initiatedBy, target: target,
            status: status, createdAt: createdAt, updatedAt: updatedAt
        )
    }
}

@Model
final class RelationshipEventRecord {
    @Attribute(.unique) var id: UUID
    var characterID: String
    var kindRawValue: String
    var actorRawValue: String
    var proposalID: UUID?
    var relationshipKindRawValue: String?
    var occurredAt: Date
    var dataVersion: Int = 1

    init(_ event: RelationshipEvent) {
        id = event.id
        characterID = event.characterID
        kindRawValue = event.kind.rawValue
        actorRawValue = event.actor.rawValue
        proposalID = event.proposalID
        relationshipKindRawValue = event.relationshipKind?.rawValue
        occurredAt = event.occurredAt
    }

    func value() throws -> RelationshipEvent {
        guard dataVersion == 1, let kind = RelationshipEvent.Kind(rawValue: kindRawValue),
              let actor = RelationshipParty(rawValue: actorRawValue) else {
            throw EverlyError.persistenceFailed
        }
        let relationshipKind = relationshipKindRawValue.flatMap(RelationshipKind.init(rawValue:))
        guard relationshipKindRawValue == nil || relationshipKind != nil else { throw EverlyError.persistenceFailed }
        return RelationshipEvent(
            id: id, characterID: characterID, kind: kind, actor: actor,
            proposalID: proposalID, relationshipKind: relationshipKind, occurredAt: occurredAt
        )
    }
}
