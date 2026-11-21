import Foundation
import SwiftData

struct ProactiveMessageDelivery: Sendable {
    let lease: LocalWorkLease
    let relationshipAtStart: ConfirmedRelationship
    let nextScheduledAt: Date
    let conversation: EverlyConversation
    let expectsExistingConversation: Bool
    let message: EverlyMessage
}

/// Commits one generated proactive message and its next schedule atomically.
@MainActor
protocol ProactiveMessageMutationRepository: AnyObject {
    func commit(_ delivery: ProactiveMessageDelivery) throws
}

@MainActor
final class SwiftDataProactiveMessageMutationRepository: ProactiveMessageMutationRepository {
    private let context: ModelContext
    private let workTracker: SwiftDataLocalWorkTracker
    private let confirmedRelationships: any ConfirmedRelationshipRepository

    init(
        context: ModelContext, workTracker: SwiftDataLocalWorkTracker,
        confirmedRelationships: any ConfirmedRelationshipRepository
    ) {
        self.context = context
        self.workTracker = workTracker
        self.confirmedRelationships = confirmedRelationships
    }

    func commit(_ delivery: ProactiveMessageDelivery) throws {
        let occurrence = delivery.lease.occurrence
        let characterID = occurrence.scopeID
        guard occurrence.kind == .proactiveMessage,
              delivery.conversation.kind == .direct,
              delivery.conversation.participantIDs == [characterID],
              delivery.message.conversationID == delivery.conversation.id,
              delivery.message.senderID == characterID,
              delivery.message.role == .assistant,
              delivery.nextScheduledAt > occurrence.dueAt else {
            throw EverlyError.itemNotFound
        }

        try workTracker.complete(delivery.lease, at: delivery.message.createdAt) {
            guard let character = try characterRecord(id: characterID),
                  !character.isArchived, character.proactiveMessagesEnabled,
                  character.nextProactiveMessageAt == occurrence.dueAt else {
                throw EverlyError.itemNotFound
            }
            let current = try confirmedRelationships.state(characterID: characterID)
            guard current.availability == .active, current == delivery.relationshipAtStart else {
                throw CancellationError()
            }
            var message = delivery.message
            if let conversation = try conversationRecord(id: delivery.conversation.id) {
                guard conversation.kindRawValue == EverlyConversationKind.direct.rawValue,
                      conversation.participantIDs == [characterID] else {
                    throw EverlyError.itemNotFound
                }
                // User actions while the model was running remain authoritative.
                conversation.updatedAt = max(conversation.updatedAt, delivery.message.createdAt)
            } else if delivery.expectsExistingConversation {
                // A user-deleted conversation must not reappear because a request finished late.
                throw EverlyError.itemNotFound
            } else if let conversation = try existingDirectConversation(characterID: characterID) {
                conversation.updatedAt = max(conversation.updatedAt, delivery.message.createdAt)
                message.conversationID = conversation.id
            } else {
                context.insert(ConversationRecord(conversation: delivery.conversation))
            }
            character.nextProactiveMessageAt = delivery.nextScheduledAt
            context.insert(MessageRecord(message: message))
        }
    }

    private func characterRecord(id: String) throws -> CharacterRecord? {
        var descriptor = FetchDescriptor<CharacterRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func conversationRecord(id: String) throws -> ConversationRecord? {
        var descriptor = FetchDescriptor<ConversationRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func existingDirectConversation(characterID: String) throws -> ConversationRecord? {
        let direct = EverlyConversationKind.direct.rawValue
        let query = FetchDescriptor<ConversationRecord>(
            predicate: #Predicate { $0.kindRawValue == direct },
            sortBy: [
                SortDescriptor(\ConversationRecord.updatedAt, order: .reverse),
                SortDescriptor(\ConversationRecord.id)
            ]
        )
        return try context.fetch(query).first { $0.participantIDs == [characterID] }
    }
}
