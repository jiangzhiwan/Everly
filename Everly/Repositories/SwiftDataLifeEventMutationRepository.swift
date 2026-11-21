import Foundation
import SwiftData

/// Commits one character-owned event together with its durable occurrence.
@MainActor
protocol LifeEventMutationRepository: AnyObject {
    func commit(_ event: CharacterLifeEvent, lease: LocalWorkLease) throws
}

@MainActor
final class SwiftDataLifeEventMutationRepository: LifeEventMutationRepository {
    private let context: ModelContext
    private let workTracker: SwiftDataLocalWorkTracker

    init(context: ModelContext, workTracker: SwiftDataLocalWorkTracker) {
        self.context = context
        self.workTracker = workTracker
    }

    func commit(_ event: CharacterLifeEvent, lease: LocalWorkLease) throws {
        let occurrence = lease.occurrence
        let characterID = occurrence.scopeID
        guard occurrence.kind == .lifeEvent, occurrence.id == event.id, characterID == event.characterID,
              event.kind == .daily, event.sourceMomentID == nil, CharacterActivityValidation.validLifeEvent(event),
              event.occurredAt >= occurrence.dueAt, event.occurredAt <= event.createdAt else {
            throw LocalWorkError.invalidOccurrence
        }
        try workTracker.complete(lease, at: event.createdAt) {
            var query = FetchDescriptor<CharacterRecord>(predicate: #Predicate { $0.id == characterID })
            query.fetchLimit = 1
            guard let character = try context.fetch(query).first,
                  !character.isArchived, character.momentsEnabled else {
                throw CancellationError()
            }
            context.insert(CharacterLifeEventRecord(event: event))
        }
    }
}
