import Foundation
import SwiftData

@main
@MainActor
struct CharacterLockCheck {
    private enum Failure: Error { case check(String) }
    private static let v3CreatedAt = Date(timeIntervalSinceReferenceDate: 900_000)

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { FileHandle.standardError.write(Data("Could not remove temporary test data.\n".utf8)) }
        }
        let storage = EverlyStorageLocation(applicationSupportURL: root)
        try verifyV5Migration(EverlyStorageLocation(applicationSupportURL: root.appendingPathComponent("v5")))
        let media = try LocalMediaStore(applicationSupportURL: storage.directory)
        let avatar = try await media.save(Data([1]), kind: .image, fileExtension: "png")
        try seedV3(storage, avatar: avatar.relativePath)
        let copyID = try await verifyLocks(storage, media: media)
        try verifyReopenAndCleanup(storage, copyID: copyID)
        print("Character lock: V3 migration, import confirmation, activity edits, stale delivery, reopen and cleanup passed.")
    }

    private static func seedV3(_ storage: EverlyStorageLocation, avatar: String) throws {
        let schema = Schema(versionedSchema: EverlySchemaV3.self)
        let configuration = ModelConfiguration("Everly", schema: schema, url: storage.database, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = container.mainContext
        context.insert(CharacterRecord(character: EverlyCharacter(
            id: "original", name: "Test", avatarPath: avatar, status: "Status", persona: "Persona",
            scenario: "", firstMessage: "", exampleDialogue: "", systemPrompt: "", lorebookJSON: nil,
            alternateGreetings: [], extensionsJSON: nil, avatarStyle: "rose", isArchived: false,
            chatModelOverride: "model", ttsVoice: "voice", proactiveMessagesEnabled: false,
            proactiveMinimumHours: 8, proactiveMaximumHours: 24, nextProactiveMessageAt: nil,
            momentsEnabled: true, momentMinimumHours: 8, momentMaximumHours: 24,
            nextMomentAt: v3CreatedAt, createdAt: v3CreatedAt, updatedAt: v3CreatedAt
        )))
        try context.save()
    }

    private static func verifyV5Migration(_ storage: EverlyStorageLocation) throws {
        try FileManager.default.createDirectory(at: storage.directory, withIntermediateDirectories: true)
        do {
            let schema = Schema(versionedSchema: EverlySchemaV5.self)
            let configuration = ModelConfiguration("Everly", schema: schema, url: storage.database, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [configuration])
            container.mainContext.insert(CharacterLockRecord(CharacterLock(
                characterID: "legacy", lockedAt: v3CreatedAt, source: .manual
            )))
            try container.mainContext.save()
        }
        let container = try EverlyModelContainerFactory.make(storage: storage)
        let locks = try container.mainContext.fetch(FetchDescriptor<CharacterLockRecord>())
        try expect(locks.count == 1 && locks.first?.characterID == "legacy", "V5 migration lost lock records")
        try expect(try container.mainContext.fetchCount(FetchDescriptor<CharacterIdentityRecord>()) == 0,
                   "V5 migration invented adult settings")
    }

    private static func verifyLocks(_ storage: EverlyStorageLocation, media: LocalMediaStore) async throws -> String {
        let container = try EverlyModelContainerFactory.make(storage: storage)
        let context = container.mainContext
        let repository = SwiftDataCharacterRepository(context: context)
        let deletions = SwiftDataCharacterDeletionRepository(context: context)
        let service = CharacterLifecycleService(
            characterRepository: repository, deletionRepository: deletions, mediaStore: media
        )
        guard let original = try repository.character(id: "original") else { throw Failure.check("Migration lost the character") }
        try expect(try repository.lock(characterID: original.id)?.source == .existing, "V3 character not locked")
        try expect(original.identity == nil, "Migration invented age and identity data")

        var changed = original
        changed.persona = "B"
        try rejectsLocked { try repository.save(changed) }
        changed = original
        changed.ttsVoice = "B"
        try rejectsLocked { try repository.save(changed) }
        changed = original
        changed.chatModelOverride = "B"
        try rejectsLocked { try repository.save(changed) }
        changed = original
        changed.avatarPath = nil
        try rejectsLocked { try repository.save(changed) }
        try rejectsLocked { try repository.create(original, source: .characterCard) }

        let viewModel = CharacterManagementViewModel(
            characterRepository: repository, lifecycleService: service, importer: FixtureCardImporter()
        )
        await viewModel.importRemoteFile(from: "https://example.test/card.json")
        try expect(try repository.fetchCharacters(includeArchived: true) == [original], "Import bypassed the preview")
        guard var draft = viewModel.takeImportedDraft() else { throw Failure.check("No import draft") }
        try expect(draft.name != original.name, "No suggested name for the copy")
        draft.name = "Confirmed Copy"
        draft.ageText = "17"
        let rejectedCopy = await viewModel.create(draft, source: .characterCard)
        try expect(rejectedCopy == nil, "An underage draft became a formal character")
        try expect(try repository.fetchCharacters(includeArchived: true) == [original], "Failed confirmation wrote data")
        draft.ageText = "２８"
        draft.identity.occupation = " Translator "
        draft.identity.routine = "Reads in the morning"
        guard let copyID = await viewModel.create(draft, source: .characterCard) else { throw Failure.check("Cannot confirm the draft") }
        try expect(copyID != original.id, "Copy reused original ID")
        try expect(try repository.character(id: copyID)?.name == "Confirmed Copy", "Copy lost draft edits")
        try expect(try repository.character(id: original.id) == original, "Copy overwrote the original")
        try expect(try repository.lock(characterID: copyID)?.source == .characterCard, "Copy lost its source")
        guard var editedCopy = try repository.character(id: copyID) else { throw Failure.check("Confirmed copy missing") }
        try expect(editedCopy.identity?.age == 28 && editedCopy.identity?.occupation == "Translator", "Adult identity did not persist")
        editedCopy.identity?.age = 29
        try rejectsLocked { try repository.updateActivity(editedCopy) }

        let activity = CharacterActivityPreferences(
            proactiveEnabled: true, proactiveMinimum: 3, proactiveMaximum: 6,
            momentsEnabled: true, momentMinimum: 3, momentMaximum: 6
        )
        try service.saveActivity(characterID: original.id, preferences: activity)
        guard let updated = try repository.character(id: original.id),
              let dueAt = updated.nextMomentAt else { throw Failure.check("Activity did not schedule a moment") }
        try expect(updated.hasSameLockedDefinition(as: original), "Activity edited the definition")
        try expect(updated.activityPreferences == activity, "Activity was not saved")
        try expect(updated.nextProactiveMessageAt != nil && dueAt != original.nextMomentAt, "Activity left stale schedules")

        let moment = EverlyMoment(
            id: "generated", authorID: original.id, text: "Test", visibility: .everyone, city: nil, mood: nil,
            imageAttachmentIDs: [], isGenerated: true, createdAt: .now, updatedAt: .now
        )
        let tracker = SwiftDataLocalWorkTracker(context: context)
        let moments = SwiftDataMomentMutationRepository(context: context, workTracker: tracker)
        let next = dueAt.addingTimeInterval(3600)
        let stale = LocalWorkOccurrence(kind: .momentPost, scopeID: original.id, dueAt: v3CreatedAt)
        guard case .acquired(let staleLease) = try tracker.claim(stale, at: dueAt) else {
            throw Failure.check("Stale test occurrence was not acquired")
        }
        do {
            try moments.commit(GeneratedMomentDelivery(
                lease: staleLease, nextMomentAt: next,
                moment: moment, attachments: []
            ))
            throw Failure.check("Stale dynamic delivery was committed")
        } catch EverlyError.itemNotFound {}
        try expect(try context.fetchCount(FetchDescriptor<MomentRecord>()) == 0, "Stale dynamic wrote data")
        try tracker.interrupt(staleLease, reason: .cancel, at: dueAt)
        let occurrence = LocalWorkOccurrence(kind: .momentPost, scopeID: original.id, dueAt: dueAt)
        guard case .acquired(let provisional) = try tracker.claim(occurrence, at: dueAt) else {
            throw Failure.check("Scheduled dynamic was not acquired")
        }
        try tracker.interrupt(provisional, reason: .pause, at: dueAt)
        guard case .acquired(let lease) = try tracker.claim(occurrence, at: dueAt) else {
            throw Failure.check("Paused dynamic was not reacquired")
        }
        do {
            try moments.commit(GeneratedMomentDelivery(
                lease: provisional, nextMomentAt: next, moment: moment, attachments: []
            ))
            throw Failure.check("Cancelled dynamic lease was accepted")
        } catch LocalWorkError.staleLease {}
        try moments.commit(GeneratedMomentDelivery(
            lease: lease, nextMomentAt: next,
            moment: moment, attachments: []
        ))
        try expect(try tracker.claim(occurrence, at: next) == .terminal, "Successful dynamic was not marked completed")
        try expect(try repository.character(id: original.id)?.nextMomentAt == next, "Valid delivery did not advance the schedule")
        try expect(try repository.character(id: original.id)?.nextProactiveMessageAt == updated.nextProactiveMessageAt,
                   "Dynamic delivery changed unrelated settings")
        try service.archive(characterID: original.id, archived: true)
        try expect(try repository.fetchCharacters(includeArchived: false).map(\.id) == [copyID], "Archive did not hide the character")
        try service.archive(characterID: original.id, archived: false)
        try await verifyAssistant(repository: repository, context: context, service: service)
        return copyID
    }

    private static func verifyAssistant(
        repository: SwiftDataCharacterRepository,
        context: ModelContext,
        service: CharacterLifecycleService
    ) async throws {
        let configurations = SwiftDataModelConfigurationRepository(context: context)
        let transport = FixtureDraftClient(response: #"{"name":"Draft","age":32,"voice":"Soft alto","occupation":"Baker"}"#)
        let assistant = CharacterDraftAssistant(configurations: configurations, client: transport)
        var draft = CharacterEditorDraft()
        draft.name = "Earlier"
        draft.chatModelOverride = "stay-local"
        draft.ttsVoice = "provider-voice"
        draft.systemPrompt = "private-extra-prompt"
        do {
            _ = try await assistant.suggest(description: "A baker", revising: draft)
            throw Failure.check("Assistant ignored missing configuration")
        } catch CharacterDraftAssistError.notAvailable {}
        try configurations.save(ModelServiceConfiguration(
            capability: .chat, baseURL: "https://example.test", apiKey: "fixture-key", modelName: "model",
            isEnabled: true, followsChatConfiguration: false, updatedAt: .now
        ))
        let before = try repository.fetchCharacters(includeArchived: true)
        let first = try await assistant.suggest(description: "A baker", revising: draft)
        try expect(first.name == "Draft" && first.ageText == "32" && first.identity.voice == "Soft alto",
                   "Structured model output did not populate the draft")
        try expect(first.ttsVoice == draft.ttsVoice && first.systemPrompt == draft.systemPrompt, "Assistant replaced private provider settings")
        let revision = CharacterDraftAssistant(
            configurations: configurations, client: FixtureDraftClient(response: #"{"occupation":"Teacher"}"#)
        )
        let updated = try await revision.suggest(description: "Change the occupation", revising: first)
        try expect(updated.name == first.name && updated.ageText == first.ageText && updated.identity.occupation == "Teacher",
                   "Revision lost fields the provider omitted")
        for response in [#"{"age":16}"#, #"{"irrelevant":true}"#, "unrecognized output", String(repeating: "A", count: 50_000)] {
            let invalid = CharacterDraftAssistant(configurations: configurations, client: FixtureDraftClient(response: response))
            do {
                _ = try await invalid.suggest(description: "Revise", revising: updated)
                throw Failure.check("Invalid model output entered the draft")
            } catch CharacterDraftAssistError.invalidSuggestion {}
        }
        try expect(try repository.fetchCharacters(includeArchived: true) == before, "AI suggestion wrote formal characters")
        let confirmed = try await service.create(updated, source: .assisted)
        try expect(confirmed.identity?.occupation == "Teacher"
                   && repository.lock(characterID: confirmed.id)?.source == .assisted, "AI confirmation lost its definition")
        let direct = DirectChatPromptBuilder().messages(context: DirectChatContext(
            character: confirmed, conversationMessages: [], digests: [], memories: [],
            userProfile: .empty, lifeDataSummary: nil
        ))
        try expect(direct.first?.content.contains("Occupation: Teacher") == true, "Character details never reached direct chat")
        guard let other = before.first else { throw Failure.check("Missing other group member") }
        let group = GroupChatPromptBuilder().messages(context: GroupChatContext(
            character: other, participants: [other, confirmed], conversationMessages: [],
            digests: [], memories: [], userProfile: .empty, lifeDataSummary: nil
        ))
        try expect(group.first?.content.contains("Occupation: Teacher") == false, "Another member's private definition leaked into the roster")
        try repository.deleteCharacter(id: confirmed.id)
    }

    private static func verifyReopenAndCleanup(_ storage: EverlyStorageLocation, copyID: String) throws {
        let container = try EverlyModelContainerFactory.make(storage: storage)
        let context = container.mainContext
        let repository = SwiftDataCharacterRepository(context: context)
        try expect(try repository.lock(characterID: copyID)?.source == .characterCard, "Lock did not survive disk reopen")
        try expect(try repository.character(id: copyID)?.identity?.routine == "Reads in the morning",
                   "Locked identity did not survive disk reopen")
        let localData = SwiftDataLocalDataRepository(context: context)
        try localData.apply(localData.makeDeletionPlan(categories: [.images], deletesAllBusinessData: false))
        guard var original = try repository.character(id: "original") else { throw Failure.check("Image cleanup removed the character") }
        try expect(original.avatarPath == nil, "Privacy cleanup is blocked by the role lock")
        original.avatarPath = "Images/new.png"
        try rejectsLocked { try repository.save(original) }
        let deletions = SwiftDataCharacterDeletionRepository(context: context)
        _ = try deletions.deleteCharacter(id: copyID, cascadeRelatedData: false)
        try expect(try context.fetchCount(FetchDescriptor<CharacterLockRecord>()) == 0, "Permanent deletion left the role lock")
        try expect(try context.fetchCount(FetchDescriptor<CharacterIdentityRecord>()) == 0, "Permanent deletion left the definition")
        try expect(try context.fetchCount(FetchDescriptor<MomentRecord>()) == 1, "Deletion removed unrelated history")
    }

    private static func rejectsLocked(_ edit: () throws -> Void) throws {
        do {
            try edit()
            throw Failure.check("Locked write was accepted")
        } catch EverlyError.characterDefinitionLocked {}
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure.check(message) }
    }
}

private struct FixtureDraftClient: ChatCompletionStreaming {
    let response: String

    func streamCompletion(
        configuration: ModelServiceConfiguration, messages: [ChatCompletionMessage]
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let request = messages.map(\.content).joined()
            let privateInputs = ["fixture-key", "provider-voice", "stay-local", "private-extra-prompt"]
            guard configuration.modelName == "model", !privateInputs.contains(where: request.contains) else {
                continuation.finish(throwing: ModelServiceError.invalidResponse)
                return
            }
            continuation.yield(response)
            continuation.finish()
        }
    }
}

private struct FixtureCardImporter: CharacterCardImporting {
    func importLocalFile(at url: URL) async throws -> ParsedCharacterCard { card }
    func importRemoteFile(from value: String) async throws -> ParsedCharacterCard { card }

    private var card: ParsedCharacterCard {
        ParsedCharacterCard(
            name: "Test", status: "", persona: "Sample", scenario: "", firstMessage: "",
            exampleDialogue: "", systemPrompt: "", lorebookJSON: nil, alternateGreetings: [],
            extensionsJSON: nil, avatarData: nil
        )
    }
}
