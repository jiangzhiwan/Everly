import Foundation
import SwiftData

@main
struct LocalWorkCheck {
    private enum TestError: Error {
        case failed(String)
        case stagingAborted
    }

    @MainActor
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            do { try FileManager.default.removeItem(at: directory) }
            catch { FileHandle.standardError.write(Data("Could not remove test data.\n".utf8)) }
        }
        let location = EverlyStorageLocation(applicationSupportURL: directory)
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        try seedV1(location, at: now)
        let interrupted = try runFirstProcess(location, now: now)

        let container = try EverlyModelContainerFactory.make(storage: location)
        let context = container.mainContext
        let tracker = SwiftDataLocalWorkTracker(context: context)
        let relationships = SwiftDataConfirmedRelationshipRepository(context: context)
        let relationship = try relationships.state(characterID: "character")
        let repo = SwiftDataProactiveMessageMutationRepository(
            context: context, workTracker: tracker, confirmedRelationships: relationships
        )
        try tracker.recoverInterruptedWork(at: now)
        let occurrence = interrupted.occurrence
        try assert(try tracker.claim(occurrence, at: now.addingTimeInterval(59)) == .unavailable, "Recovered work did not back off")
        let resumed = try acquire(tracker, occurrence, at: now.addingTimeInterval(60))
        try assert(resumed.token != interrupted.token, "Recovery reused an invalid token")
        try tracker.interrupt(interrupted, reason: .cancel, at: now)
        try verifyStale(repo, lease: interrupted, relationship: relationship, date: now)

        // A local conversation created while the network request was in progress wins.
        let manual = conversation(id: "manual", at: now.addingTimeInterval(90))
        context.insert(ConversationRecord(conversation: manual))
        try context.save()
        try repo.commit(delivery(lease: resumed, relationship: relationship, date: now.addingTimeInterval(60)))
        let messages = try context.fetch(FetchDescriptor<MessageRecord>())
        try assert(messages.map(\.id).sorted() == ["outgoing", "v1-message"], "Migration or message commit lost data")
        try assert(messages.first(where: { $0.id == "outgoing" })?.conversationID == manual.id, "Duplicate direct conversation")
        let conversations = try context.fetch(FetchDescriptor<ConversationRecord>())
        try assert(conversations.count == 1 && conversations.first?.updatedAt == manual.updatedAt && conversations.first?.isPinned == true,
                   "Late delivery overwrote newer activity or settings")
        try assert(try tracker.claim(occurrence, at: now.addingTimeInterval(500)) == .terminal, "Completed task became runnable")
        try verifyStale(repo, lease: resumed, relationship: relationship, date: now)

        try verifyRetryAndRollback(tracker, context: context, now: now)
        try verifyDeletedConversation(
            tracker, repo: repo, context: context, relationship: relationship, now: now, id: manual.id
        )
        print("Local work: V1 migration, disk recovery, bounded retry, rollback, stale tokens, and proactive delivery passed.")
    }

    @MainActor
    private static func seedV1(_ location: EverlyStorageLocation, at date: Date) throws {
        try FileManager.default.createDirectory(at: location.directory, withIntermediateDirectories: true)
        let schema = Schema(versionedSchema: EverlySchemaV1.self)
        let configuration = ModelConfiguration("Everly", schema: schema, url: location.database, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = container.mainContext
        context.insert(CharacterRecord(character: character(at: date)))
        context.insert(MessageRecord(message: message(id: "v1-message", in: "old", at: date)))
        try context.save()
    }

    @MainActor
    private static func runFirstProcess(_ location: EverlyStorageLocation, now: Date) throws -> LocalWorkLease {
        let container = try EverlyModelContainerFactory.make(storage: location)
        let tracker = SwiftDataLocalWorkTracker(context: container.mainContext)
        let occurrence = LocalWorkOccurrence(kind: .proactiveMessage, scopeID: "character", dueAt: now)
        try assert(try tracker.claim(occurrence, at: now.addingTimeInterval(-1)) == .unavailable, "Early work ran")
        let first = try acquire(tracker, occurrence, at: now)
        try assert(try tracker.claim(occurrence, at: now) == .unavailable, "Concurrent claim succeeded")
        try tracker.interrupt(first, reason: .pause, at: now)
        let second = try acquire(tracker, occurrence, at: now)
        try assert(first.token != second.token, "Resume reused token")
        return second
    }

    @MainActor
    private static func verifyRetryAndRollback(
        _ tracker: SwiftDataLocalWorkTracker, context: ModelContext, now: Date
    ) throws {
        let occurrence = LocalWorkOccurrence(kind: .proactiveMessage, scopeID: "retry", dueAt: now)
        let first = try acquire(tracker, occurrence, at: now)
        do {
            try tracker.complete(first, at: now) {
                context.insert(MessageRecord(message: message(id: "rolled-back", in: "old", at: now)))
                throw TestError.stagingAborted
            }
            throw TestError.failed("Expected staging to fail")
        } catch TestError.stagingAborted {}
        let count = try context.fetchCount(FetchDescriptor<MessageRecord>(
            predicate: #Predicate { $0.id == "rolled-back" }
        ))
        try assert(count == 0, "Partial message survived rollback")
        try tracker.interrupt(first, reason: .retry, at: now)
        let second = try acquire(tracker, occurrence, at: now.addingTimeInterval(60))
        try tracker.interrupt(second, reason: .retry, at: now.addingTimeInterval(60))
        try assert(try tracker.claim(occurrence, at: now.addingTimeInterval(179)) == .unavailable, "Second retry ran early")
        let third = try acquire(tracker, occurrence, at: now.addingTimeInterval(180))
        try tracker.interrupt(third, reason: .retry, at: now.addingTimeInterval(180))
        try assert(try tracker.claim(occurrence, at: now.addingTimeInterval(500)) == .terminal, "Retry limit bypassed")
    }

    @MainActor
    private static func verifyDeletedConversation(
        _ tracker: SwiftDataLocalWorkTracker, repo: SwiftDataProactiveMessageMutationRepository,
        context: ModelContext, relationship: ConfirmedRelationship, now: Date, id: String
    ) throws {
        let next = now.addingTimeInterval(3_660)
        let occurrence = LocalWorkOccurrence(kind: .proactiveMessage, scopeID: "character", dueAt: next)
        let lease = try acquire(tracker, occurrence, at: next)
        let query = FetchDescriptor<ConversationRecord>(predicate: #Predicate { $0.id == id })
        guard let current = try context.fetch(query).first else { throw TestError.failed("Missing conversation") }
        context.delete(current)
        try context.save()
        do {
            try repo.commit(ProactiveMessageDelivery(
                lease: lease, relationshipAtStart: relationship, nextScheduledAt: next.addingTimeInterval(3_600),
                conversation: conversation(id: id, at: next), expectsExistingConversation: true,
                message: message(id: "late", in: id, at: next)
            ))
            throw TestError.failed("Deleted conversation was restored")
        } catch EverlyError.itemNotFound {}
        try assert(try context.fetchCount(query) == 0, "Deleted conversation persisted")
    }

    @MainActor
    private static func acquire(
        _ tracker: SwiftDataLocalWorkTracker, _ occurrence: LocalWorkOccurrence, at date: Date
    ) throws -> LocalWorkLease {
        guard case .acquired(let lease) = try tracker.claim(occurrence, at: date) else {
            throw TestError.failed("Expected claim")
        }
        return lease
    }

    @MainActor
    private static func verifyStale(
        _ repo: SwiftDataProactiveMessageMutationRepository, lease: LocalWorkLease,
        relationship: ConfirmedRelationship, date: Date
    ) throws {
        do {
            try repo.commit(delivery(lease: lease, relationship: relationship, date: date))
            throw TestError.failed("Stale lease accepted")
        } catch LocalWorkError.staleLease {}
    }

    private static func delivery(
        lease: LocalWorkLease, relationship: ConfirmedRelationship, date: Date
    ) -> ProactiveMessageDelivery {
        ProactiveMessageDelivery(
            lease: lease, relationshipAtStart: relationship, nextScheduledAt: date.addingTimeInterval(3_600),
            conversation: conversation(id: "generated", at: date), expectsExistingConversation: false,
            message: message(id: "outgoing", in: "generated", at: date)
        )
    }

    private static func conversation(id: String, at date: Date) -> EverlyConversation {
        EverlyConversation(
            id: id, title: "Direct", kind: .direct, participantIDs: ["character"], participantOrder: ["character"],
            groupReplyMode: .automatic, selectedResponderID: nil, generatesVoiceReplies: false,
            isPinned: id == "manual", lastReadAt: nil, createdAt: date, updatedAt: date
        )
    }

    private static func character(at date: Date) -> EverlyCharacter {
        EverlyCharacter(
            id: "character", name: "Character", avatarPath: nil, status: "", persona: "", scenario: "",
            firstMessage: "", exampleDialogue: "", systemPrompt: "", lorebookJSON: nil, alternateGreetings: [],
            extensionsJSON: nil, avatarStyle: "rose", isArchived: false, chatModelOverride: nil, ttsVoice: nil,
            proactiveMessagesEnabled: true, proactiveMinimumHours: 1, proactiveMaximumHours: 2,
            nextProactiveMessageAt: date, momentsEnabled: false, momentMinimumHours: 8, momentMaximumHours: 24,
            nextMomentAt: nil, createdAt: date, updatedAt: date
        )
    }

    private static func message(id: String, in conversation: String, at date: Date) -> EverlyMessage {
        EverlyMessage(
            id: id, conversationID: conversation, senderID: "character", senderName: "Character",
            role: .assistant, text: "Message", status: .sent, errorCode: nil, attachmentIDs: [],
            replacesMessageID: nil, createdAt: date, updatedAt: date
        )
    }

    private static func assert(_ condition: @autoclosure () throws -> Bool, _ description: String) throws {
        guard try condition() else { throw TestError.failed(description) }
    }
}
