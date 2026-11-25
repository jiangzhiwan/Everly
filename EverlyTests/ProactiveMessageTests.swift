import Foundation
import SwiftData
import XCTest
@testable import Everly

@MainActor
final class ProactiveMessageTests: XCTestCase {
    func testLiveProviderCompletesForegroundLifeAndSocialWorkOnce() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let baseURL = environment["EVERLY_LIVE_TEST_BASE_URL"],
              let modelName = environment["EVERLY_LIVE_TEST_MODEL"] else {
            throw XCTSkip("Configure the opt-in loopback chat provider.")
        }
        guard URLComponents(string: baseURL)?.host == "127.0.0.1" else {
            return XCTFail("The live test must target an isolated loopback provider.")
        }
        let fixture = try makeFixture(client: OpenAICompatibleChatClient())
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        try saveChatConfiguration(in: fixture, modelName: modelName, baseURL: baseURL)
        var first = makeCharacter(id: "live-life-a", nextDate: nil)
        first.name = "Robin"
        first.persona = "A botanical illustrator who likes reading in the morning."
        first.proactiveMessagesEnabled = false
        var second = makeCharacter(id: "live-life-b", nextDate: nil)
        second.name = "Morgan"
        second.persona = "A friendly gardener who collaborates with botanical illustrators."
        second.proactiveMessagesEnabled = false
        second.momentsEnabled = false
        try dependencies.characterRepository.save(first)
        try dependencies.characterRepository.save(second)

        let date = Date.now
        let shell = AppShellViewModel(dependencies: dependencies)
        let activity = dependencies.characterActivityRepository
        let context = dependencies.modelContainer.mainContext
        func foreground() async {
            shell.applicationDidBecomeInactive(at: date.addingTimeInterval(-7_200))
            await shell.applicationDidBecomeActive(at: date)
        }
        shell.automationSettingsFeature.preferences.automaticMomentsEnabled = false
        shell.automationSettingsFeature.preferences.autonomousSocialEnabled = true
        shell.automationSettingsFeature.preferences.autonomousSocialCharacterIDs = [first.id]
        await foreground()
        XCTAssertTrue(try context.fetch(FetchDescriptor<LocalWorkRecord>()).isEmpty)

        shell.automationSettingsFeature.preferences.lifeEventsEnabled = true
        shell.automationSettingsFeature.preferences.autonomousSocialCharacterIDs.insert(second.id)
        await foreground()
        let records = try context.fetch(FetchDescriptor<LocalWorkRecord>())
        let expectedWork = [LocalWorkOccurrence.Kind.lifeEvent, .socialIntroduction]
        XCTAssertEqual(Set(records.map(\.kind)), Set(expectedWork.map(\.rawValue)))
        XCTAssertEqual(records.count, 2)
        XCTAssertTrue(records.allSatisfy { $0.status == LocalWorkStatus.completed.rawValue && $0.attemptCount == 1 })
        let life = try XCTUnwrap(activity.lifeEvents(characterID: first.id, limit: 2).first)
        XCTAssertFalse(life.title.isEmpty)
        XCTAssertFalse(life.summary.isEmpty)
        XCTAssertTrue(shell.lifeActivityTitles[first.id] == life.title)
        XCTAssertTrue(try activity.lifeEvents(characterID: second.id, limit: 1).isEmpty)
        XCTAssertTrue(try dependencies.momentRepository.fetchMoments().isEmpty)

        // A completed decision may be skip, in which case no bond or event is written.
        let bonds = try activity.socialBonds(characterID: first.id)
        XCTAssertLessThanOrEqual(bonds.count, 1)
        XCTAssertEqual(try activity.socialBonds(characterID: second.id), bonds)
        if let bond = bonds.first {
            XCTAssertNotEqual(bond.kind, .family)
            let events = try activity.socialEvents(bondID: bond.id, limit: 2)
            XCTAssertEqual(events.map(\.kind), [.interaction])
            XCTAssertEqual(Set(events.first?.participantIDs ?? []), Set([first.id, second.id]))
        }

        await foreground()
        let workAfterReentry = try context.fetch(FetchDescriptor<LocalWorkRecord>())
        XCTAssertEqual(workAfterReentry.count, 2)
        XCTAssertTrue(workAfterReentry.allSatisfy { $0.attemptCount == 1 })
        XCTAssertEqual(try activity.lifeEvents(characterID: first.id, limit: 2).count, 1)
        XCTAssertEqual(try activity.socialBonds(characterID: first.id), bonds)
    }

    func testAutonomousIntroductionRequiresBothPermissionsAndRespectsRelationshipPause() async throws {
        let client = RecordingProactiveChatClient(steps: [.success("collaborator")])
        let fixture = try makeFixture(client: client)
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        let date = Date.now
        try saveChatConfiguration(in: fixture)
        var first = makeCharacter(id: "social-a", nextDate: nil)
        first.proactiveMessagesEnabled = false
        first.momentsEnabled = false
        var second = makeCharacter(id: "social-b", nextDate: nil)
        second.proactiveMessagesEnabled = false
        second.momentsEnabled = false
        try dependencies.characterRepository.save(first)
        try dependencies.characterRepository.save(second)
        try dependencies.memoryRepository.save(EverlyMemory(
            id: "private-a", characterID: first.id, conversationID: nil, kind: .event,
            title: "never in social input", detail: "private direct chat detail",
            occurredAt: date, createdAt: date, updatedAt: date
        ))

        let shell = AppShellViewModel(dependencies: dependencies)
        shell.automationSettingsFeature.preferences.autonomousSocialEnabled = true
        shell.automationSettingsFeature.preferences.autonomousSocialCharacterIDs = [first.id]
        shell.applicationDidBecomeInactive(at: date.addingTimeInterval(-7_200))
        await shell.applicationDidBecomeActive(at: date)
        XCTAssertTrue(client.requests.isEmpty)

        shell.automationSettingsFeature.preferences.autonomousSocialCharacterIDs.insert(second.id)
        let pausedAt = date.addingTimeInterval(1)
        try dependencies.confirmedRelationshipRepository.apply(.userControl(.pause), characterID: second.id, at: pausedAt)
        shell.applicationDidBecomeInactive(at: date.addingTimeInterval(-7_200))
        await shell.applicationDidBecomeActive(at: pausedAt)
        XCTAssertTrue(client.requests.isEmpty)

        let resumedAt = date.addingTimeInterval(2)
        try dependencies.confirmedRelationshipRepository.apply(.userControl(.resume), characterID: second.id, at: resumedAt)
        shell.applicationDidBecomeInactive(at: date.addingTimeInterval(-7_200))
        await shell.applicationDidBecomeActive(at: resumedAt)
        XCTAssertEqual(client.requests.count, 1)
        XCTAssertFalse(client.requests.first?.messages.contains { $0.content.contains("private direct chat detail") } ?? true)
        let bonds = try dependencies.characterActivityRepository.socialBonds(characterID: first.id)
        XCTAssertEqual(bonds.map(\.kind), [.collaborator])
        XCTAssertEqual(try dependencies.characterActivityRepository.socialBonds(characterID: second.id), bonds)

        shell.applicationDidBecomeInactive(at: date.addingTimeInterval(-7_200))
        await shell.applicationDidBecomeActive(at: resumedAt)
        XCTAssertEqual(client.requests.count, 1)
    }

    func testAutonomousSocialActivityUsesSharedFactsAndDoesNotChain() async throws {
        let client = RecordingProactiveChatClient(steps: [
            .success("cooperation"), .success("reconciliation"), .success("gathering")
        ])
        let fixture = try makeFixture(client: client)
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let previousDay = date.addingTimeInterval(-86_400)
        try saveChatConfiguration(in: fixture)
        let participants = ["activity-a", "activity-b"]
        for id in participants {
            var character = makeCharacter(id: id, nextDate: nil)
            character.proactiveMessagesEnabled = false
            character.momentsEnabled = false
            try dependencies.characterRepository.save(character)
        }
        let bondID = CharacterSocialBond.id(for: participants[0], b: participants[1])
        let activity = dependencies.characterActivityRepository
        let bond = CharacterSocialBond(
            id: bondID, firstCharacterID: participants[0], secondCharacterID: participants[1],
            kind: .friend, createdAt: previousDay, updatedAt: previousDay
        )
        try activity.save(bond)
        try activity.recordSocialActivity(CharacterSocialEvent(
            id: "activity-dispute", bondID: bondID, participantIDs: participants, kind: .dispute,
            title: "Shared disagreement", summary: "Do not send this text to the provider",
            occurredAt: previousDay, createdAt: previousDay, updatedAt: previousDay
        ))
        let shell = AppShellViewModel(dependencies: dependencies)
        func foreground(at time: Date) async {
            shell.applicationDidBecomeInactive(at: time.addingTimeInterval(-7_200))
            await shell.applicationDidBecomeActive(at: time)
        }
        shell.automationSettingsFeature.preferences.autonomousSocialCharacterIDs = Set(participants)
        await foreground(at: date)
        XCTAssertTrue(client.requests.isEmpty)
        shell.automationSettingsFeature.preferences.autonomousSocialActivitiesEnabled = true
        await foreground(at: date)
        XCTAssertEqual(client.requests.count, 1)
        XCTAssertEqual(try activity.socialEvents(bondID: bondID, limit: 5).map(\.kind), [.dispute])

        let retry = date.addingTimeInterval(61)
        await foreground(at: retry)
        let events = try activity.socialEvents(bondID: bondID, limit: 5)
        XCTAssertEqual(events.map(\.kind), [.reconciliation, .dispute])
        XCTAssertEqual(Set(events.first?.participantIDs ?? []), Set(participants))
        for id in participants {
            XCTAssertEqual(try activity.emotion(characterID: id)?.valence, .positive)
            XCTAssertEqual(try dependencies.memoryRepository.fetchMemories(characterID: id).count, 2)
        }
        XCTAssertTrue(client.requests.allSatisfy { request in
            !request.messages.contains { $0.content.contains("Do not send this text") }
        })
        await foreground(at: retry.addingTimeInterval(86_399))
        XCTAssertEqual(client.requests.count, 2)
        await foreground(at: retry.addingTimeInterval(86_400))
        XCTAssertEqual(client.requests.count, 3)
        XCTAssertEqual(try activity.socialEvents(bondID: bondID, limit: 1).first?.kind, .gathering)
    }

    func testSocialGroupInvitationRequiresConfirmationAndShareUsesOnlyPublicEventType() async throws {
        let client = RecordingProactiveChatClient(steps: [.success("group_invitation")])
        let fixture = try makeFixture(client: client)
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        let activity = dependencies.characterActivityRepository
        let groups = dependencies.socialGroupRepository
        let date = Date.now
        let previousDay = date.addingTimeInterval(-86_400)
        let ids = ["group-a", "group-b"]
        try saveChatConfiguration(in: fixture)
        for id in ids {
            var character = makeCharacter(id: id, nextDate: nil)
            character.proactiveMessagesEnabled = false
            character.momentsEnabled = false
            try dependencies.characterRepository.save(character)
        }
        let bond = CharacterSocialBond(
            id: CharacterSocialBond.id(for: ids[0], b: ids[1]), firstCharacterID: ids[0], secondCharacterID: ids[1],
            kind: .friend, createdAt: previousDay, updatedAt: previousDay
        )
        try activity.save(bond)
        let shared = CharacterSocialEvent(
            id: "event-to-share", bondID: bond.id, participantIDs: ids, kind: .gathering,
            title: "An event title", summary: "Unshared notes", occurredAt: previousDay,
            createdAt: previousDay, updatedAt: previousDay
        )
        try activity.recordSocialActivity(shared)

        let shell = AppShellViewModel(dependencies: dependencies)
        shell.automationSettingsFeature.preferences.autonomousSocialCharacterIDs = Set(ids)
        shell.automationSettingsFeature.preferences.autonomousSocialActivitiesEnabled = true
        shell.applicationDidBecomeInactive(at: date.addingTimeInterval(-7_200))
        await shell.applicationDidBecomeActive(at: date)

        let invitation = try XCTUnwrap(activity.socialEvents(bondID: bond.id, limit: 1).first)
        XCTAssertEqual(invitation.kind, .groupInvitation)
        XCTAssertTrue(try dependencies.conversationRepository.fetchConversations().isEmpty)
        let draft = try groups.prepare(bondID: bond.id, eventID: invitation.id)
        XCTAssertNil(draft.sharedText)
        shell.automationSettingsFeature.preferences.autonomousSocialCharacterIDs.remove(ids[1])
        XCTAssertThrowsError(try groups.accept(draft, userName: "User", at: date))
        XCTAssertTrue(try dependencies.conversationRepository.fetchConversations().isEmpty)
        shell.automationSettingsFeature.preferences.autonomousSocialCharacterIDs.insert(ids[1])
        let groupID = try groups.accept(draft, userName: "User", at: date)
        XCTAssertEqual(try groups.accept(draft, userName: "User", at: date), groupID)
        XCTAssertEqual(try dependencies.conversationRepository.conversation(id: groupID)?.participantOrder, ids)
        XCTAssertTrue(try dependencies.conversationRepository.fetchMessages(conversationID: groupID).isEmpty)

        let share = try groups.prepare(bondID: bond.id, eventID: shared.id)
        let approvedText = try XCTUnwrap(share.sharedText)
        XCTAssertFalse(approvedText.contains(shared.summary))
        XCTAssertFalse(approvedText.contains(shared.title))
        XCTAssertEqual(try groups.accept(share, userName: "User", at: date), groupID)
        XCTAssertEqual(try groups.accept(share, userName: "User", at: date), groupID)
        let authorized = try dependencies.conversationRepository.fetchSharedGroupMessages(
            conversationID: groupID, participantIDs: Set(ids), candidateIDs: nil
        )
        XCTAssertEqual(authorized.map(\.text), [approvedText])
        XCTAssertEqual(client.requests.count, 1)
    }

    func testLifeSupplementIsOptInBoundedAndDoesNotReadAnotherCharactersLife() async throws {
        let client = RecordingProactiveChatClient(steps: [
            .success(#"{"title":"Read a novel","summary":"Finished a chapter after breakfast."}"#)
        ])
        let fixture = try makeFixture(client: client)
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        let date = Date.now
        try saveChatConfiguration(in: fixture)
        var first = makeCharacter(id: "life-a", nextDate: nil)
        first.proactiveMessagesEnabled = false
        first.nextMomentAt = date.addingTimeInterval(3_600)
        var second = makeCharacter(id: "life-b", nextDate: nil)
        second.proactiveMessagesEnabled = false
        second.momentsEnabled = false
        try dependencies.characterRepository.save(first)
        try dependencies.characterRepository.save(second)
        try dependencies.characterActivityRepository.save(CharacterLifeEvent(
            id: "private-activity", characterID: second.id, kind: .daily, title: "Private activity",
            summary: "Other character's private note.", sourceMomentID: nil, occurredAt: date,
            createdAt: date, updatedAt: date
        ))
        let shell = AppShellViewModel(dependencies: dependencies)
        shell.automationSettingsFeature.preferences.automaticMomentsEnabled = false
        shell.applicationDidBecomeInactive(at: date.addingTimeInterval(-7_200))
        await shell.applicationDidBecomeActive(at: date)
        XCTAssertTrue(client.requests.isEmpty)

        shell.automationSettingsFeature.preferences.lifeEventsEnabled = true
        shell.applicationDidBecomeInactive(at: date.addingTimeInterval(-7_200))
        await shell.applicationDidBecomeActive(at: date)
        XCTAssertEqual(client.requests.count, 1)
        XCTAssertFalse(client.requests.first?.messages.contains { $0.content.contains("Private activity") } ?? true)
        let events = try dependencies.characterActivityRepository.lifeEvents(characterID: first.id, limit: 5)
        XCTAssertEqual(events.map(\.title), ["Read a novel"])
        XCTAssertEqual(shell.lifeActivityTitles[first.id], "Read a novel")
        XCTAssertNil(shell.lifeActivityTitles[second.id])
        XCTAssertTrue(try dependencies.momentRepository.fetchMoments().isEmpty)

        shell.applicationDidBecomeInactive(at: date.addingTimeInterval(-7_200))
        await shell.applicationDidBecomeActive(at: date)
        XCTAssertEqual(client.requests.count, 1)
        XCTAssertEqual(try dependencies.characterActivityRepository.lifeEvents(characterID: first.id, limit: 5).count, 1)
    }

    func testGlobalPauseCancelsActiveAutomaticContactAndCanResume() async throws {
        let client = RecordingProactiveChatClient(steps: [.suspended, .success("Ready to chat.")])
        let fixture = try makeFixture(client: client)
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        let date = Date.now
        try saveChatConfiguration(in: fixture)
        try dependencies.characterRepository.save(makeCharacter(id: "global-pause", nextDate: date))
        let shell = AppShellViewModel(dependencies: dependencies)

        let pass = Task { await shell.applicationDidBecomeActive(at: date) }
        await waitUntil { client.requests.count == 1 }
        shell.automationSettingsFeature.preferences.isPaused = true
        await pass.value
        XCTAssertEqual(client.terminationCount, 1)
        XCTAssertTrue(try dependencies.conversationRepository.fetchConversations().isEmpty)

        shell.applicationDidBecomeInactive()
        await shell.applicationDidBecomeActive(at: date.addingTimeInterval(1))
        XCTAssertEqual(client.requests.count, 1)

        shell.automationSettingsFeature.preferences.isPaused = false
        shell.applicationDidBecomeInactive()
        await shell.applicationDidBecomeActive(at: date.addingTimeInterval(2))
        XCTAssertEqual(client.requests.count, 2)
        XCTAssertEqual(try dependencies.conversationRepository.fetchConversations().count, 1)
    }

    func testExplicitChatPreemptsAnAutomaticRequestAndBlocksAnotherStart() async throws {
        let client = RecordingProactiveChatClient(steps: [.suspended, .suspended])
        let fixture = try makeFixture(client: client)
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        try saveChatConfiguration(in: fixture)
        let date = Date.now
        let character = makeCharacter(id: "interactive-first", nextDate: date)
        try dependencies.characterRepository.save(character)
        let conversation = makeConversation(id: "interactive-chat", character: character, date: date)
        try dependencies.conversationRepository.save(conversation)
        let shell = AppShellViewModel(dependencies: dependencies)
        shell.load()

        let automatedPass = Task { await shell.applicationDidBecomeActive(at: date) }
        await waitUntil { client.requests.count == 1 }
        shell.sendMessage("Hello there", to: conversation.id)
        await waitUntil { client.requests.count == 2 && client.terminationCount == 1 }
        XCTAssertFalse(dependencies.automationBudget.allows(.momentInteraction))
        XCTAssertTrue(try dependencies.conversationRepository.fetchMessages(conversationID: conversation.id)
            .allSatisfy { $0.role == .user || $0.status != .sent })

        shell.stopGenerating(conversationID: conversation.id)
        shell.applicationDidBecomeInactive()
        await automatedPass.value
        XCTAssertTrue(dependencies.automationBudget.allows(.momentInteraction))
    }

    func testCharacterLifecycleSchedulesChangesAndDisablesProactiveMessages() async throws {
        let scheduler = FixedProactiveIntervalScheduler(hours: 5)
        let fixture = try makeFixture(scheduler: scheduler)
        defer { fixture.cleanup() }
        var draft = CharacterEditorDraft()
        draft.ageText = "28"
        draft.name = "知夏"
        draft.proactiveMessagesEnabled = true
        draft.proactiveMinimumHours = 3
        draft.proactiveMaximumHours = 6

        let created = try await fixture.dependencies.characterLifecycleService.create(draft, source: .manual)
        XCTAssertEqual(created.proactiveMinimumHours, 3)
        XCTAssertEqual(created.proactiveMaximumHours, 6)
        let createdNextDate = try XCTUnwrap(created.nextProactiveMessageAt)
        XCTAssertEqual(createdNextDate.timeIntervalSince(created.updatedAt), 5 * 3_600, accuracy: 0.01)

        var unchanged = CharacterEditorDraft(character: created)
        unchanged.status = "刚刚在线"
        try fixture.dependencies.characterLifecycleService.saveActivity(
            characterID: created.id, preferences: unchanged.activityPreferences
        )
        let unchangedSchedule = try XCTUnwrap(fixture.dependencies.characterRepository.character(id: created.id))
        XCTAssertEqual(unchangedSchedule.nextProactiveMessageAt, created.nextProactiveMessageAt)

        var changed = CharacterEditorDraft(character: unchangedSchedule)
        changed.proactiveMinimumHours = 4
        changed.proactiveMaximumHours = 8
        try fixture.dependencies.characterLifecycleService.saveActivity(
            characterID: created.id, preferences: changed.activityPreferences
        )
        let changedSchedule = try XCTUnwrap(fixture.dependencies.characterRepository.character(id: created.id))
        XCTAssertNotEqual(changedSchedule.nextProactiveMessageAt, created.nextProactiveMessageAt)

        var disabled = CharacterEditorDraft(character: changedSchedule)
        disabled.proactiveMessagesEnabled = false
        try fixture.dependencies.characterLifecycleService.saveActivity(
            characterID: created.id, preferences: disabled.activityPreferences
        )
        let savedDisabled = try XCTUnwrap(fixture.dependencies.characterRepository.character(id: created.id))
        XCTAssertNil(savedDisabled.nextProactiveMessageAt)
    }

    func testCharacterLifecycleRejectsInvalidProactiveIntervals() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        var draft = CharacterEditorDraft()
        draft.ageText = "28"
        draft.name = "边界测试"
        draft.proactiveMessagesEnabled = true
        draft.proactiveMinimumHours = 169
        draft.proactiveMaximumHours = 169
        draft.avatarData = Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        )

        do {
            _ = try await fixture.dependencies.characterLifecycleService.create(draft, source: .manual)
            XCTFail("Expected an invalid proactive interval")
        } catch {
            guard case .invalidInput = error as? EverlyError else {
                XCTFail("Expected invalid input, got \(error)")
                return
            }
        }
        XCTAssertEqual(try fixture.dependencies.characterRepository.fetchCharacters(includeArchived: true), [])
        let imageStorageUsage = try await fixture.dependencies.mediaStore.storageUsage(kind: .image)
        XCTAssertEqual(imageStorageUsage, 0)
    }

    func testSystemSchedulerAlwaysReturnsDateInsideConfiguredRange() {
        let scheduler = SystemProactiveIntervalScheduler()
        let start = Date(timeIntervalSince1970: 1_000)

        for _ in 0..<200 {
            let date = scheduler.nextDate(after: start, hours: 3...7)
            XCTAssertGreaterThanOrEqual(date, start.addingTimeInterval(3 * 3_600))
            XCTAssertLessThanOrEqual(date, start.addingTimeInterval(7 * 3_600))
        }
    }

    func testMissingScheduleInitializesWithoutGeneratingAndFutureScheduleDoesNothing() async throws {
        let scheduler = FixedProactiveIntervalScheduler(hours: 4)
        let client = RecordingProactiveChatClient(steps: [.success("不应生成")])
        let fixture = try makeFixture(client: client, scheduler: scheduler)
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 10_000)
        try fixture.dependencies.characterRepository.save(
            makeCharacter(id: "missing-date", nextDate: nil)
        )

        let initialized = await fixture.dependencies.proactiveMessageCoordinator.processDueMessages(at: now)
        XCTAssertEqual(initialized.scheduledCharacterCount, 1)
        XCTAssertEqual(initialized.deliveredMessageCount, 0)
        XCTAssertEqual(client.requests.count, 0)
        XCTAssertEqual(
            try fixture.dependencies.characterRepository.character(id: "missing-date")?.nextProactiveMessageAt,
            now.addingTimeInterval(4 * 3_600)
        )

        let future = await fixture.dependencies.proactiveMessageCoordinator.processDueMessages(at: now.addingTimeInterval(1))
        XCTAssertEqual(future, ProactiveProcessingResult())
        XCTAssertEqual(client.requests.count, 0)
    }

    func testDueMessageUsesOverrideAndReusesDirectConversation() async throws {
        let client = RecordingProactiveChatClient(steps: [.success(" 想起你了。 ")])
        let scheduler = FixedProactiveIntervalScheduler(hours: 7)
        let fixture = try makeFixture(client: client, scheduler: scheduler)
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 20_000)
        let character = makeCharacter(
            id: "due-character",
            modelOverride: "character-model",
            nextDate: now.addingTimeInterval(-1)
        )
        try fixture.dependencies.characterRepository.save(character)
        try saveChatConfiguration(in: fixture, modelName: "global-model")
        let conversation = makeConversation(id: "existing-direct", character: character, date: now.addingTimeInterval(-100))
        try fixture.dependencies.conversationRepository.save(conversation)

        let result = await fixture.dependencies.proactiveMessageCoordinator.processDueMessages(at: now)

        XCTAssertEqual(result.deliveredMessageCount, 1)
        XCTAssertEqual(result.failedAttemptCount, 0)
        XCTAssertEqual(client.requests.map(\.modelName), ["character-model"])
        XCTAssertTrue(client.requests[0].messages.contains { message in
            message.role == .system && message.content.contains("Initiate one natural, concise reply")
        })
        XCTAssertEqual(try fixture.dependencies.conversationRepository.fetchConversations().map(\.id), [conversation.id])
        let message = try XCTUnwrap(
            fixture.dependencies.conversationRepository.fetchMessages(conversationID: conversation.id).first
        )
        XCTAssertEqual(message.text, "想起你了。")
        XCTAssertEqual(message.usesParagraphBubbles, true)
        XCTAssertEqual(message.role, .assistant)
        XCTAssertEqual(message.senderID, character.id)
        XCTAssertEqual(
            try fixture.dependencies.characterRepository.character(id: character.id)?.nextProactiveMessageAt,
            now.addingTimeInterval(7 * 3_600)
        )
    }

    func testDeletedDirectConversationIsRecreated() async throws {
        let fixture = try makeFixture(
            client: RecordingProactiveChatClient(steps: [.success("重新联系你。")])
        )
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 30_000)
        let character = makeCharacter(id: "recreate", nextDate: now.addingTimeInterval(-1))
        try fixture.dependencies.characterRepository.save(character)
        try saveChatConfiguration(in: fixture)
        let deleted = makeConversation(id: "deleted-direct", character: character, date: now)
        try fixture.dependencies.conversationRepository.save(deleted)
        try fixture.dependencies.conversationRepository.deleteConversation(id: deleted.id)

        let result = await fixture.dependencies.proactiveMessageCoordinator.processDueMessages(at: now)

        XCTAssertEqual(result.deliveredMessageCount, 1)
        let recreated = try XCTUnwrap(fixture.dependencies.conversationRepository.fetchConversations().first)
        XCTAssertNotEqual(recreated.id, deleted.id)
        XCTAssertEqual(recreated.participantIDs, [character.id])
        XCTAssertEqual(try fixture.dependencies.conversationRepository.fetchMessages(conversationID: recreated.id).count, 1)
    }

    func testConcurrentChecksShareOneRunAndProcessEachCharacterOnce() async throws {
        let client = RecordingProactiveChatClient(steps: [.success("只发送一次。")])
        let fixture = try makeFixture(client: client)
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 40_000)
        try fixture.dependencies.characterRepository.save(
            makeCharacter(id: "concurrent", nextDate: now.addingTimeInterval(-1))
        )
        try saveChatConfiguration(in: fixture)

        async let first = fixture.dependencies.proactiveMessageCoordinator.processDueMessages(at: now)
        async let second = fixture.dependencies.proactiveMessageCoordinator.processDueMessages(at: now)
        let results = await [first, second]
        var dueAgain = try XCTUnwrap(
            fixture.dependencies.characterRepository.character(id: "concurrent")
        )
        dueAgain.nextProactiveMessageAt = now.addingTimeInterval(-1)
        try fixture.dependencies.characterRepository.save(dueAgain)
        let third = await fixture.dependencies.proactiveMessageCoordinator.processDueMessages(at: now.addingTimeInterval(1))

        XCTAssertEqual(results[0], results[1])
        XCTAssertEqual(results[0].deliveredMessageCount, 1)
        XCTAssertEqual(third.deliveredMessageCount, 0)
        XCTAssertEqual(client.requests.count, 1)
    }

    func testMissingModelAdvancesScheduleAndTransientFailureBacksOff() async throws {
        let scheduler = FixedProactiveIntervalScheduler(hours: 6)
        let client = RecordingProactiveChatClient(steps: [.failure(.serviceUnavailable), .success("重试成功。")])
        let fixture = try makeFixture(client: client, scheduler: scheduler)
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 50_000)
        try fixture.dependencies.characterRepository.save(
            makeCharacter(id: "no-model", nextDate: now.addingTimeInterval(-1))
        )

        let noModel = await fixture.dependencies.proactiveMessageCoordinator.processDueMessages(at: now)
        XCTAssertEqual(noModel.failedAttemptCount, 1)
        XCTAssertEqual(client.requests.count, 0)
        XCTAssertEqual(try fixture.dependencies.conversationRepository.fetchConversations(), [])
        XCTAssertEqual(
            try fixture.dependencies.characterRepository.character(id: "no-model")?.nextProactiveMessageAt,
            now.addingTimeInterval(6 * 3_600)
        )

        let secondFixture = try makeFixture(client: client, scheduler: scheduler)
        defer { secondFixture.cleanup() }
        try secondFixture.dependencies.characterRepository.save(
            makeCharacter(id: "model-failure", nextDate: now.addingTimeInterval(-1))
        )
        try saveChatConfiguration(in: secondFixture)
        let failure = await secondFixture.dependencies.proactiveMessageCoordinator.processDueMessages(at: now)
        XCTAssertEqual(failure.failedAttemptCount, 1)
        XCTAssertEqual(client.requests.count, 1)
        XCTAssertEqual(try secondFixture.dependencies.conversationRepository.fetchConversations(), [])
        let early = await secondFixture.dependencies.proactiveMessageCoordinator.processDueMessages(at: now.addingTimeInterval(59))
        XCTAssertEqual(early, ProactiveProcessingResult())
        XCTAssertEqual(client.requests.count, 1)
        let retry = await secondFixture.dependencies.proactiveMessageCoordinator.processDueMessages(at: now.addingTimeInterval(60))
        XCTAssertEqual(retry.deliveredMessageCount, 1)
        XCTAssertEqual(client.requests.count, 2)
    }

    func testApplicationActivationProcessesDueMessageAndReloadsVisibleState() async throws {
        let fixture = try makeFixture(
            client: RecordingProactiveChatClient(steps: [.success("前台见。")])
        )
        defer { fixture.cleanup() }
        try fixture.dependencies.characterRepository.save(
            makeCharacter(id: "active-refresh", nextDate: .distantPast)
        )
        try saveChatConfiguration(in: fixture)
        let viewModel = AppShellViewModel(dependencies: fixture.dependencies)
        viewModel.load()
        XCTAssertEqual(viewModel.conversations, [])

        await viewModel.applicationDidBecomeActive()

        XCTAssertEqual(viewModel.conversations.count, 1)
        let conversationID = try XCTUnwrap(viewModel.conversations.first?.id)
        XCTAssertEqual(viewModel.messages(for: conversationID).map(\.text), ["前台见。"])
    }

    func testForegroundBudgetIsSharedAcrossWorkTypesAndPersistsAcrossReopen() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyAutomationTests-\(UUID().uuidString)", isDirectory: true)
        defer {
            // Temporary test data can already have been removed during cleanup.
            try? FileManager.default.removeItem(at: rootURL)
        }
        let location = EverlyStorageLocation(applicationSupportURL: rootURL)
        let client = RecordingProactiveChatClient(steps: Array(repeating: .success("Sample response."), count: 9))
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var budgetTime = date
        func makeDependencies() throws -> AppDependencies {
            try AppDependencies(
                modelContainer: EverlyModelContainerFactory.make(storage: location),
                mediaStore: LocalMediaStore(applicationSupportURL: location.directory),
                chatCompletion: client,
                proactiveIntervalScheduler: FixedProactiveIntervalScheduler(hours: 8),
                automationNow: { budgetTime },
                accountSession: AccountSessionStore(fixtureTier: .ultra)
            )
        }

        do {
            let dependencies = try makeDependencies()
            try saveChatConfiguration(in: ProactiveFixture(dependencies: dependencies, rootURL: rootURL))
            for index in 0..<8 {
                var character = makeCharacter(id: "combined-\(index)", nextDate: date)
                character.nextMomentAt = date
                try dependencies.characterRepository.save(character)
            }
            let shell = AppShellViewModel(dependencies: dependencies)
            async let first: Void = shell.applicationDidBecomeActive(at: date)
            async let duplicate: Void = shell.applicationDidBecomeActive(at: date)
            _ = await (first, duplicate)
            await shell.applicationDidBecomeActive(at: date)
            XCTAssertEqual(client.requests.count, 3)
            XCTAssertEqual(try dependencies.conversationRepository.fetchConversations().count, 2)
            XCTAssertEqual(try dependencies.momentRepository.fetchMoments().count, 1)
            shell.applicationDidBecomeInactive(at: date)
            await shell.applicationDidBecomeActive(at: date.addingTimeInterval(1))
            XCTAssertEqual(client.requests.count, 4)
        }

        let reopened = try makeDependencies()
        let shell = AppShellViewModel(dependencies: reopened)
        await shell.applicationDidBecomeActive(at: date.addingTimeInterval(2))
        XCTAssertEqual(client.requests.count, 6)
        let usage = try XCTUnwrap(reopened.resourceUsageRepository.usage(dayKey: "2023-11-14").first)
        XCTAssertEqual(usage.kind, .automaticTask)
        XCTAssertEqual(usage.requestCount, 6)
        shell.applicationDidBecomeInactive(at: date.addingTimeInterval(2))
        budgetTime = date.addingTimeInterval(7_200)
        await shell.applicationDidBecomeActive(at: budgetTime)
        XCTAssertEqual(client.requests.count, 8)
        XCTAssertEqual(try reopened.resourceUsageRepository.usage(dayKey: "2023-11-15").first?.requestCount, 2)
    }

    func testForegroundPassChargesEachWorkStartToItsOwnUTCDay() async throws {
        let beforeMidnight = Date(timeIntervalSince1970: 1_700_006_399)
        var budgetTime = beforeMidnight
        let client = RecordingProactiveChatClient(steps: [.suspended, .success("Sample moment.")])
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyAutomationMidnightTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootURL) } // Cleanup is best effort for temporary fixtures.
        let dependencies = try AppDependencies(
            modelContainer: EverlyModelContainerFactory.make(isStoredInMemoryOnly: true),
            mediaStore: LocalMediaStore(applicationSupportURL: rootURL),
            chatCompletion: client,
            automationNow: { budgetTime },
            accountSession: AccountSessionStore(fixtureTier: .ultra)
        )
        try saveChatConfiguration(in: ProactiveFixture(dependencies: dependencies, rootURL: rootURL))
        var character = makeCharacter(id: "midnight", nextDate: beforeMidnight)
        character.nextMomentAt = beforeMidnight
        try dependencies.characterRepository.save(character)
        let shell = AppShellViewModel(dependencies: dependencies)

        let pass = Task { await shell.applicationDidBecomeActive(at: beforeMidnight) }
        defer { pass.cancel() }
        await waitUntil { client.hasSuspendedRequest }
        guard client.hasSuspendedRequest else { return }
        budgetTime = beforeMidnight.addingTimeInterval(2)
        client.failSuspendedRequest(.serviceUnavailable)
        await pass.value

        XCTAssertEqual(client.requests.count, 2)
        XCTAssertEqual(try dependencies.momentRepository.fetchMoments().count, 1)
        let previous = try XCTUnwrap(dependencies.resourceUsageRepository.usage(dayKey: "2023-11-14").first)
        let current = try XCTUnwrap(dependencies.resourceUsageRepository.usage(dayKey: "2023-11-15").first)
        XCTAssertEqual(previous.requestCount, 1)
        XCTAssertEqual(previous.createdAt, beforeMidnight)
        XCTAssertEqual(current.requestCount, 1)
        XCTAssertEqual(current.createdAt, budgetTime)
    }

    func testArchivedCharacterIsSkippedAndNotRestoredAfterGenerationFailure() async throws {
        let client = RecordingProactiveChatClient(steps: [.suspended])
        let fixture = try makeFixture(client: client)
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 60_000)
        try fixture.dependencies.characterRepository.save(
            makeCharacter(id: "archive-during-request", nextDate: now.addingTimeInterval(-1))
        )
        try saveChatConfiguration(in: fixture)

        let task = Task {
            await fixture.dependencies.proactiveMessageCoordinator.processDueMessages(at: now)
        }
        defer { task.cancel() }
        await waitUntil { client.hasSuspendedRequest }
        guard client.hasSuspendedRequest else { return }
        try fixture.dependencies.characterRepository.setArchived(true, characterID: "archive-during-request")
        client.failSuspendedRequest(.serviceUnavailable)
        let result = await task.value

        XCTAssertEqual(result.failedAttemptCount, 0)
        XCTAssertTrue(try XCTUnwrap(
            fixture.dependencies.characterRepository.character(id: "archive-during-request")
        ).isArchived)
        XCTAssertEqual(try fixture.dependencies.conversationRepository.fetchConversations(), [])

        try fixture.dependencies.characterRepository.save(
            makeCharacter(id: "already-archived", isArchived: true, nextDate: now.addingTimeInterval(-1))
        )
        let skipped = await fixture.dependencies.proactiveMessageCoordinator.processDueMessages(at: now)
        XCTAssertEqual(skipped, ProactiveProcessingResult())
        XCTAssertEqual(client.requests.count, 1)
    }

    func testCancellationDoesNotConsumeProcessAttemptAndCanRetry() async throws {
        let client = RecordingProactiveChatClient(steps: [.suspended, .success("回来后重试。")])
        let fixture = try makeFixture(client: client)
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 70_000)
        try fixture.dependencies.characterRepository.save(
            makeCharacter(id: "cancelled", nextDate: now.addingTimeInterval(-1))
        )
        try saveChatConfiguration(in: fixture)

        let firstTask = Task {
            await fixture.dependencies.proactiveMessageCoordinator.processDueMessages(at: now)
        }
        await waitUntil { client.requests.count == 1 }
        fixture.dependencies.proactiveMessageCoordinator.cancel()
        let firstResult = await firstTask.value
        let retryResult = await fixture.dependencies.proactiveMessageCoordinator.processDueMessages(at: now)

        XCTAssertEqual(firstResult.deliveredMessageCount, 0)
        XCTAssertEqual(retryResult.deliveredMessageCount, 1)
        XCTAssertEqual(client.requests.count, 2)
        XCTAssertEqual(client.terminationCount, 1)
    }

    func testInactiveRelationshipsSkipDueContactUntilUserResumes() async throws {
        let client = RecordingProactiveChatClient(steps: [.success("已恢复联系。")])
        let fixture = try makeFixture(client: client)
        defer { fixture.cleanup() }
        try saveChatConfiguration(in: fixture)
        let dependencies = fixture.dependencies
        let now = Date.now
        var paused = makeCharacter(id: "paused", nextDate: now)
        paused.createdAt = now.addingTimeInterval(-60)
        var ended = makeCharacter(id: "ended", nextDate: now)
        ended.createdAt = paused.createdAt
        try dependencies.characterRepository.save(paused)
        try dependencies.characterRepository.save(ended)
        let relationships = dependencies.confirmedRelationshipRepository
        try relationships.apply(.userControl(.pause), characterID: paused.id, at: now)
        try relationships.apply(.userControl(.end), characterID: ended.id, at: now)

        let skipped = await dependencies.proactiveMessageCoordinator.processDueMessages(at: now)
        XCTAssertEqual(skipped, ProactiveProcessingResult())
        XCTAssertTrue(client.requests.isEmpty)
        XCTAssertTrue(try dependencies.conversationRepository.fetchConversations().isEmpty)

        let later = now.addingTimeInterval(1)
        try relationships.apply(.userControl(.resume), characterID: paused.id, at: later)
        let resumed = await dependencies.proactiveMessageCoordinator.processDueMessages(at: later)
        XCTAssertEqual(resumed.deliveredMessageCount, 1)
        let conversations = try dependencies.conversationRepository.fetchConversations()
        XCTAssertEqual(conversations.map(\.participantIDs), [[paused.id]])
        XCTAssertEqual(client.requests.count, 1)
    }

    func testPausingInFlightContactCancelsOnlyThatCharacterAndAllowsFreshWorkAfterResume() async throws {
        let client = RecordingProactiveChatClient(steps: [
            .suspended, .success("另一位角色的消息。"), .success("恢复后的新消息。")
        ])
        let fixture = try makeFixture(client: client)
        defer { fixture.cleanup() }
        try saveChatConfiguration(in: fixture)
        let dependencies = fixture.dependencies
        let now = Date.now
        var first = makeCharacter(id: "first", nextDate: now.addingTimeInterval(-10))
        first.createdAt = now.addingTimeInterval(-60)
        try dependencies.characterRepository.save(first)
        try dependencies.characterRepository.save(makeCharacter(id: "second", nextDate: now))
        let relationships = dependencies.confirmedRelationshipRepository

        let pass = Task { await dependencies.proactiveMessageCoordinator.processDueMessages(at: now) }
        await waitUntil { client.requests.count == 1 }
        try relationships.apply(.userControl(.pause), characterID: first.id, at: now)
        // Unblock the old implementation if cancellation never arrives.
        await waitUntil { client.terminationCount == 1 }
        client.failSuspendedRequest(.serviceUnavailable)
        let result = await pass.value
        XCTAssertEqual(result.deliveredMessageCount, 1)
        XCTAssertEqual(result.failedAttemptCount, 0)
        XCTAssertEqual(try dependencies.conversationRepository.fetchConversations().map(\.participantIDs), [["second"]])

        let resumedAt = now.addingTimeInterval(1)
        try relationships.apply(.userControl(.resume), characterID: first.id, at: resumedAt)
        let fresh = await dependencies.proactiveMessageCoordinator.processDueMessages(at: resumedAt)
        XCTAssertEqual(fresh.deliveredMessageCount, 1)
        XCTAssertEqual(client.requests.count, 3)
    }

    private func makeFixture(
        client: any ChatCompletionStreaming = RecordingProactiveChatClient(steps: []),
        scheduler: FixedProactiveIntervalScheduler = FixedProactiveIntervalScheduler(hours: 8)
    ) throws -> ProactiveFixture {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyProactiveTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        return ProactiveFixture(
            dependencies: try AppDependencies.inMemory(
                applicationSupportURL: rootURL,
                chatCompletion: client,
                proactiveIntervalScheduler: scheduler,
                accountSession: AccountSessionStore(fixtureTier: .ultra)
            ),
            rootURL: rootURL
        )
    }

    private func makeCharacter(
        id: String,
        isArchived: Bool = false,
        modelOverride: String? = nil,
        nextDate: Date?
    ) -> EverlyCharacter {
        EverlyCharacter(
            id: id,
            name: "主动角色",
            avatarPath: nil,
            status: "",
            persona: "会自然地关心用户",
            scenario: "",
            firstMessage: "",
            exampleDialogue: "",
            systemPrompt: "",
            lorebookJSON: nil,
            alternateGreetings: [],
            extensionsJSON: nil,
            avatarStyle: AvatarStyle.rose.rawValue,
            isArchived: isArchived,
            chatModelOverride: modelOverride,
            ttsVoice: nil,
            proactiveMessagesEnabled: true,
            proactiveMinimumHours: 2,
            proactiveMaximumHours: 10,
            nextProactiveMessageAt: nextDate,
            momentsEnabled: true,
            momentMinimumHours: 8,
            momentMaximumHours: 24,
            nextMomentAt: nil,
            createdAt: .now,
            updatedAt: .now
        )
    }

    private func makeConversation(
        id: String,
        character: EverlyCharacter,
        date: Date
    ) -> EverlyConversation {
        EverlyConversation(
            id: id,
            title: character.name,
            kind: .direct,
            participantIDs: [character.id],
            participantOrder: [character.id],
            groupReplyMode: .automatic,
            selectedResponderID: character.id,
            generatesVoiceReplies: false,
            isPinned: false,
            lastReadAt: nil,
            createdAt: date,
            updatedAt: date
        )
    }

    private func saveChatConfiguration(
        in fixture: ProactiveFixture,
        modelName: String = "chat-model",
        baseURL: String = "https://example.com/v1"
    ) throws {
        try fixture.dependencies.modelConfigurationRepository.save(ModelServiceConfiguration(
            capability: .chat,
            baseURL: baseURL,
            apiKey: "",
            modelName: modelName,
            isEnabled: true,
            followsChatConfiguration: false,
            updatedAt: .now
        ))
    }

    private func waitUntil(
        timeout: TimeInterval = 2,
        condition: @escaping @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            await Task.yield()
        }
        XCTAssertTrue(condition())
    }
}

private struct FixedProactiveIntervalScheduler: ProactiveIntervalScheduling {
    let hours: Int

    func nextDate(after date: Date, hours: ClosedRange<Int>) -> Date {
        date.addingTimeInterval(TimeInterval(self.hours * 3_600))
    }
}

private final class RecordingProactiveChatClient: ChatCompletionStreaming, @unchecked Sendable {
    enum Step {
        case success(String)
        case failure(ModelServiceError)
        case suspended
    }

    struct Request: Sendable {
        let modelName: String
        let messages: [ChatCompletionMessage]
    }

    private let lock = NSLock()
    private var steps: [Step]
    private var storedRequests: [Request] = []
    private var suspendedContinuation: AsyncThrowingStream<String, Error>.Continuation?
    private var storedTerminationCount = 0

    init(steps: [Step]) {
        self.steps = steps
    }

    var requests: [Request] { locked { storedRequests } }
    var hasSuspendedRequest: Bool { locked { suspendedContinuation != nil } }
    var terminationCount: Int { locked { storedTerminationCount } }

    func streamCompletion(
        configuration: ModelServiceConfiguration,
        messages: [ChatCompletionMessage]
    ) -> AsyncThrowingStream<String, Error> {
        let step: Step = locked {
            storedRequests.append(Request(modelName: configuration.modelName, messages: messages))
            return steps.isEmpty ? .failure(.invalidResponse) : steps.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            switch step {
            case .success(let text):
                continuation.yield(text)
                continuation.finish()
            case .failure(let error):
                continuation.finish(throwing: error)
            case .suspended:
                continuation.onTermination = { [weak self] _ in
                    self?.locked {
                        self?.storedTerminationCount += 1
                        self?.suspendedContinuation = nil
                    }
                }
                locked { suspendedContinuation = continuation }
            }
        }
    }

    func failSuspendedRequest(_ error: ModelServiceError) {
        let continuation = locked { suspendedContinuation }
        continuation?.finish(throwing: error)
    }

    @discardableResult
    private func locked<T>(_ operation: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return operation()
    }
}

private struct ProactiveFixture {
    let dependencies: AppDependencies
    let rootURL: URL

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}
