import Foundation
import SwiftData

@main
@MainActor
struct RelationshipStorageCheck {
    private enum Failure: Error { case assertion(String) }
    private static let now = Date(timeIntervalSinceReferenceDate: 700_000)

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { FileHandle.standardError.write(Data("Could not remove temporary test data.\n".utf8)) }
        }
        let storage = EverlyStorageLocation(applicationSupportURL: root)
        try seedV4(storage)
        let pending = try request(storage)
        try verifyReopen(storage, pending: pending)
        print("Relationship storage: V4 migration, bilateral consent, independent relationships, stale controls and deletion passed.")
    }

    private static func seedV4(_ storage: EverlyStorageLocation) throws {
        try FileManager.default.createDirectory(at: storage.directory, withIntermediateDirectories: true)
        let schema = Schema(versionedSchema: EverlySchemaV4.self)
        let configuration = ModelConfiguration("Everly", schema: schema, url: storage.database, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = container.mainContext
        for id in ["one", "two"] {
            context.insert(CharacterRecord(character: EverlyCharacter(
                id: id, name: "Test", avatarPath: nil, status: "", persona: "", scenario: "",
                firstMessage: "", exampleDialogue: "", systemPrompt: "", lorebookJSON: nil,
                alternateGreetings: [], extensionsJSON: nil, avatarStyle: "rose", isArchived: false,
                chatModelOverride: nil, ttsVoice: nil, proactiveMessagesEnabled: false,
                proactiveMinimumHours: 8, proactiveMaximumHours: 24, nextProactiveMessageAt: nil,
                momentsEnabled: false, momentMinimumHours: 8, momentMaximumHours: 24, nextMomentAt: nil,
                createdAt: now, updatedAt: now
            )))
        }
        context.insert(RelationshipRecord(relationship: EverlyRelationship(
            id: "legacy", characterID: "one", stage: .bestFriend, closeness: 100, updatedAt: now
        )))
        try context.save()
    }

    private static func request(_ storage: EverlyStorageLocation) throws -> UUID {
        let container = try EverlyModelContainerFactory.make(storage: storage)
        let context = container.mainContext
        let repository = SwiftDataConfirmedRelationshipRepository(context: context)
        try expect(try repository.state(characterID: "one").kind == nil, "Legacy scores created formal consent")
        try expect(try context.fetchCount(FetchDescriptor<RelationshipRecord>()) == 1, "Migration lost legacy context")
        let id = UUID()
        try repository.apply(.propose(id: id, kind: .lover, by: .character), characterID: "one", at: now)
        try expect(try repository.state(characterID: "one").kind == nil, "Proposal applied without confirmation")
        try expect(try repository.pendingProposal(characterID: "two") == nil, "Cross-character proposal leaked")
        try rejects(.wrongParty) {
            try repository.apply(.respond(proposalID: id, accept: true, by: .character), characterID: "one", at: now)
        }
        try rejects(.staleProposal) {
            try repository.apply(.respond(proposalID: id, accept: true, by: .user), characterID: "two", at: now)
        }
        return id
    }

    private static func verifyReopen(_ storage: EverlyStorageLocation, pending id: UUID) throws {
        let container = try EverlyModelContainerFactory.make(storage: storage)
        let context = container.mainContext
        let repository = SwiftDataConfirmedRelationshipRepository(context: context)
        let overview = RelationshipsFeatureViewModel(
            characterRepository: SwiftDataCharacterRepository(context: context),
            memoryRepository: SwiftDataMemoryRepository(context: context),
            confirmedRelationships: repository
        )
        overview.load()
        try expect(overview.filteredPeople(searchText: "", relationshipFilter: .close, groupID: nil).isEmpty,
                   "Presentation treated a legacy score as a confirmed relationship")
        try expect(overview.confirmedLabel(characterID: "one") == AppLocalization.string("尚未确认关系"),
                   "Unconfirmed label did not match the stored state")
        try expect(try repository.pendingProposal(characterID: "one")?.id == id, "Pending request did not persist")
        let date = now.addingTimeInterval(10)
        let accepted = try repository.apply(.respond(proposalID: id, accept: true, by: .user), characterID: "one", at: date)
        try expect(accepted.kind == .lover, "Opposite party's consent had no effect")
        overview.load()
        try expect(overview.filteredPeople(searchText: "", relationshipFilter: .close, groupID: nil).map(\.id) == ["one"],
                   "Presentation did not show the newly confirmed relationship")
        try rejects(.staleProposal) {
            try repository.apply(.respond(proposalID: id, accept: true, by: .user), characterID: "one", at: date)
        }
        let refused = UUID()
        try repository.apply(.propose(id: refused, kind: .partner, by: .character), characterID: "one", at: date)
        try repository.apply(.respond(proposalID: refused, accept: false, by: .user), characterID: "one", at: date)
        try rejects(.repeatedRejectedProposal) {
            try repository.apply(.propose(id: UUID(), kind: .partner, by: .character), characterID: "one", at: date)
        }
        try rejects(.invalidReduction) {
            try repository.apply(.userControl(.reduce(to: .family)), characterID: "one", at: date)
        }
        let beforePause = UUID()
        try repository.apply(.propose(id: beforePause, kind: .partner, by: .user), characterID: "one", at: date)
        let paused = try repository.apply(.userControl(.pause), characterID: "one", at: date)
        try expect(paused.availability == .paused && paused.kind == .lover, "Pause changed relationship type")
        try repository.apply(.userControl(.resume), characterID: "one", at: date)
        try rejects(.staleProposal) {
            try repository.apply(.respond(proposalID: beforePause, accept: true, by: .character), characterID: "one", at: date)
        }
        let reduced = try repository.apply(.userControl(.reduce(to: .friend)), characterID: "one", at: date)
        try expect(reduced.kind == .friend, "User cannot unilaterally reduce relationship")
        let second = UUID()
        try repository.apply(.propose(id: second, kind: .lover, by: .user), characterID: "two", at: date)
        try repository.apply(.respond(proposalID: second, accept: true, by: .character), characterID: "two", at: date)
        let ended = try repository.apply(.userControl(.end), characterID: "one", at: date)
        try expect(ended.availability == .ended && ended.kind == nil, "User cannot end relationship")
        try expect(try repository.state(characterID: "two").kind == .lover, "Ending one relationship changed another")
        try rejects(.inactive) {
            try repository.apply(.propose(id: UUID(), kind: .lover, by: .character), characterID: "one", at: date)
        }
        let events = try repository.recentEvents(characterID: "two", limit: 1000)
        try expect(events.count == 2 && events.allSatisfy { $0.characterID == "two" }, "Event history leaked another relationship")

        let operations = SwiftDataLocalDataRepository(context: context)
        let stale = try operations.makeDeletionPlan(categories: [.memories], deletesAllBusinessData: false)
        try repository.apply(.userControl(.pause), characterID: "two", at: date)
        do {
            try operations.apply(stale)
            throw Failure.assertion("Changed relationship did not invalidate a stale cleanup plan")
        } catch EverlyError.persistenceFailed {}
        _ = try SwiftDataCharacterDeletionRepository(context: context).deleteCharacter(id: "one", cascadeRelatedData: true)
        try expect(try context.fetchCount(FetchDescriptor<ConfirmedRelationshipRecord>()) == 1, "Cascade affected another relationship")
        try operations.apply(operations.makeDeletionPlan(categories: [.memories], deletesAllBusinessData: false))
        try expect(try context.fetchCount(FetchDescriptor<ConfirmedRelationshipRecord>()) == 0, "Category left relationship state")
        try expect(try context.fetchCount(FetchDescriptor<RelationshipProposalRecord>()) == 0, "Category left proposals")
        try expect(try context.fetchCount(FetchDescriptor<RelationshipEventRecord>()) == 0, "Category left relationship history")
        try expect(try context.fetchCount(FetchDescriptor<CharacterRecord>()) == 1, "Category removed an active character")
    }

    private static func rejects(_ expected: RelationshipTransitionError, _ operation: () throws -> Void) throws {
        do {
            try operation()
            throw Failure.assertion("Unexpected successful relationship transition")
        } catch let error as RelationshipTransitionError {
            try expect(error == expected, "Unexpected relationship transition error")
        }
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure.assertion(message) }
    }
}
