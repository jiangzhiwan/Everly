import Foundation
import XCTest
@testable import Everly

@MainActor
final class CharacterActivityRepositoryTests: XCTestCase {
    private var fixture: AppDependencies.InMemoryFixture?

    override func setUp() async throws {
        fixture = try AppDependencies.InMemoryFixture.make()
    }

    override func tearDown() async throws {
        fixture?.cleanup()
        fixture = nil
    }

    func testEmotionUpsertsKeepOneCurrentStatePerCharacter() throws {
        guard let dependencies = fixture?.dependencies else { return XCTFail("fixture unavailable") }
        let repository = dependencies.characterActivityRepository
        try dependencies.characterRepository.save(makeCharacter(id: "emotion-character"))

        try repository.save(CharacterEmotion(
            characterID: "emotion-character", moodKey: "期待", valence: .positive,
            summary: "期待周末", updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        ))
        try repository.save(CharacterEmotion(
            characterID: "emotion-character", moodKey: "平静", valence: .neutral,
            summary: "读完日记", updatedAt: Date(timeIntervalSince1970: 1_700_000_100)
        ))

        let stored = try repository.emotion(characterID: "emotion-character")
        XCTAssertEqual(stored?.moodKey, "平静")
        XCTAssertEqual(stored?.valence, .neutral)

        XCTAssertThrowsError(try repository.save(CharacterEmotion(
            characterID: "missing", moodKey: "无", valence: .neutral, summary: "", updatedAt: Date()
        )))
    }

    func testLifeEventsRoundTripUpsertAndDelete() throws {
        guard let dependencies = fixture?.dependencies else { return XCTFail("fixture unavailable") }
        let repository = dependencies.characterActivityRepository
        try dependencies.characterRepository.save(makeCharacter(id: "life-character"))
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        var event = CharacterLifeEvent(
            id: "life-1", characterID: "life-character", kind: .daily, title: "晨跑",
            summary: "公园里遇到摊主", sourceMomentID: nil, occurredAt: now, createdAt: now, updatedAt: now
        )
        try repository.save(event)
        event.title = "晨跑（雨中）"
        event.updatedAt = now.addingTimeInterval(60)
        try repository.save(event)

        var events = try repository.lifeEvents(characterID: "life-character", limit: 10)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.title, "晨跑（雨中）")

        try repository.deleteLifeEvent(id: "life-1")
        events = try repository.lifeEvents(characterID: "life-character", limit: 10)
        XCTAssertTrue(events.isEmpty)

        XCTAssertThrowsError(try repository.save(CharacterLifeEvent(
            id: "life-2", characterID: "missing", kind: .daily, title: "无效",
            summary: "", sourceMomentID: nil, occurredAt: now, createdAt: now, updatedAt: now
        )))
    }

    func testSocialBondsResolveFromBothSidesAndCascadeEvents() throws {
        guard let dependencies = fixture?.dependencies else { return XCTFail("fixture unavailable") }
        let repository = dependencies.characterActivityRepository
        try dependencies.characterRepository.save(makeCharacter(id: "bond-a"))
        try dependencies.characterRepository.save(makeCharacter(id: "bond-b"))
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let bondID = CharacterSocialBond.id(for: "bond-a", b: "bond-b")
        try repository.save(CharacterSocialBond(
            id: bondID, firstCharacterID: "bond-a", secondCharacterID: "bond-b",
            kind: .collaborator, createdAt: now, updatedAt: now
        ))
        try repository.save(CharacterSocialEvent(
            id: "social-1", bondID: bondID, participantIDs: ["bond-a", "bond-b"],
            kind: .cooperation, title: "合作画展", summary: "分工明确",
            occurredAt: now, createdAt: now, updatedAt: now
        ))

        XCTAssertEqual(try repository.socialBonds(characterID: "bond-b").map(\.id), [bondID])
        XCTAssertEqual(try repository.socialEvents(bondID: bondID, limit: 5).count, 1)

        try repository.deleteSocialBond(id: bondID)
        XCTAssertTrue(try repository.socialBonds(characterID: "bond-a").isEmpty)
        XCTAssertTrue(try repository.socialEvents(bondID: bondID, limit: 5).isEmpty)
    }

    func testUserIntroductionIsIdempotentAndRejectsUnrelatedParticipants() throws {
        let dependencies = try XCTUnwrap(fixture?.dependencies)
        let repository = dependencies.characterActivityRepository
        let viewModel = CharacterSocialViewModel(
            characters: dependencies.characterRepository, activity: repository, groups: dependencies.socialGroupRepository
        )
        for id in ["intro-a", "intro-b", "intro-c"] {
            try dependencies.characterRepository.save(makeCharacter(id: id))
        }

        XCTAssertTrue(viewModel.introduce(characterID: "intro-a", peerID: "intro-b", kind: .collaborator))
        XCTAssertTrue(viewModel.introduce(characterID: "intro-b", peerID: "intro-a", kind: .rival))
        XCTAssertEqual(viewModel.entries.first?.bond.kind, .collaborator)
        XCTAssertEqual(viewModel.entries.first?.events.count, 1)
        XCTAssertEqual(viewModel.candidates.map(\.id), ["intro-c"])
        let bond = try XCTUnwrap(viewModel.entries.first?.bond)
        let date = Date.now
        XCTAssertThrowsError(try repository.save(CharacterSocialEvent(
            id: "forged-event", bondID: bond.id, participantIDs: ["intro-a", "intro-c"],
            kind: .cooperation, title: "Rejected", summary: "",
            occurredAt: date, createdAt: date, updatedAt: date
        )))
        XCTAssertTrue(try repository.socialBonds(characterID: "intro-c").isEmpty)
        XCTAssertEqual(try repository.socialEvents(bondID: bond.id, limit: 10).count, 1)
    }

    func testSocialActivityKeepsPrivateParticipantEffectsAndRemovesDerivedMemoriesWithBond() throws {
        let dependencies = try XCTUnwrap(fixture?.dependencies)
        let activity = dependencies.characterActivityRepository
        let viewModel = CharacterSocialViewModel(
            characters: dependencies.characterRepository, activity: activity, groups: dependencies.socialGroupRepository
        )
        for id in ["effects-a", "effects-b", "effects-c"] {
            try dependencies.characterRepository.save(makeCharacter(id: id))
        }
        XCTAssertTrue(viewModel.introduce(characterID: "effects-a", peerID: "effects-b", kind: .friend))
        let bond = try XCTUnwrap(viewModel.entries.first?.bond)
        viewModel.recordActivity(.dispute, bond: bond, characterID: "effects-a")
        let events = try activity.socialEvents(bondID: bond.id, limit: 5)
        let event = try XCTUnwrap(events.first)
        XCTAssertEqual(event.kind, .dispute)
        for id in ["effects-a", "effects-b"] {
            let memories = try dependencies.memoryRepository.fetchMemories(characterID: id)
            XCTAssertEqual(memories.count, 2)
            let derived = try XCTUnwrap(memories.first { $0.id == CharacterSocialEvent.memoryID(eventID: event.id, characterID: id) })
            XCTAssertEqual(derived.source, .socialEvent)
            XCTAssertEqual(derived.visibility, .internalOnly)
            XCTAssertEqual(derived.title, event.title)
            XCTAssertEqual(try activity.emotion(characterID: id)?.valence, .negative)
        }
        XCTAssertTrue(try dependencies.memoryRepository.fetchMemories(characterID: "effects-c").isEmpty)
        try activity.deleteSocialBond(id: bond.id)
        XCTAssertTrue(try dependencies.memoryRepository.fetchMemories(characterID: "effects-a").isEmpty)
        XCTAssertTrue(try dependencies.memoryRepository.fetchMemories(characterID: "effects-b").isEmpty)
    }

    func testKeepsakesValidateAttachmentBinding() throws {
        guard let dependencies = fixture?.dependencies else { return XCTFail("fixture unavailable") }
        let repository = dependencies.characterActivityRepository
        try dependencies.characterRepository.save(makeCharacter(id: "keep-character"))
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        try repository.save(KeepsakeReference(
            id: "keep-1", characterID: "keep-character", kind: .manual, sourceID: "moment-1",
            mediaAttachmentID: nil, note: "值得纪念", createdAt: now, updatedAt: now
        ))
        XCTAssertEqual(try repository.keepsakes(characterID: "keep-character").count, 1)
        XCTAssertEqual(try repository.keepsakes(characterID: nil).count, 1)

        XCTAssertThrowsError(try repository.save(KeepsakeReference(
            id: "keep-2", characterID: "keep-character", kind: .media, sourceID: "x",
            mediaAttachmentID: "missing-attachment", note: "", createdAt: now, updatedAt: now
        )))

        try repository.deleteKeepsake(id: "keep-1")
        XCTAssertTrue(try repository.keepsakes(characterID: nil).isEmpty)
    }

    func testResourceUsageAccumulatesPerDayAndStableID() throws {
        guard let dependencies = fixture?.dependencies else { return XCTFail("fixture unavailable") }
        let repository = dependencies.resourceUsageRepository
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let id = "usage:chat:2026-11-20"

        try repository.record(ResourceUsageRecord(
            id: id, characterID: "usage-character", kind: .chatRequest,
            requestCount: 2, inputTokenCount: 500, outputTokenCount: 200, mediaCount: 0,
            dayKey: "2026-11-20", createdAt: now, updatedAt: now
        ))
        try repository.record(ResourceUsageRecord(
            id: id, characterID: "usage-character", kind: .chatRequest,
            requestCount: 1, inputTokenCount: 250, outputTokenCount: 100, mediaCount: 0,
            dayKey: "2026-11-20", createdAt: now, updatedAt: now.addingTimeInterval(30)
        ))

        let tallies = try repository.usage(dayKey: "2026-11-20")
        XCTAssertEqual(tallies.count, 1)
        XCTAssertEqual(tallies.first?.requestCount, 3)
        XCTAssertEqual(tallies.first?.inputTokenCount, 750)
        XCTAssertEqual(tallies.first?.outputTokenCount, 300)

        XCTAssertThrowsError(try repository.record(ResourceUsageRecord(
            id: "usage:zero", characterID: nil, kind: .chatRequest,
            requestCount: 0, inputTokenCount: 0, outputTokenCount: 0, mediaCount: 0,
            dayKey: "2026-11-20", createdAt: now, updatedAt: now
        )))
    }

    func testCharacterCascadeRemovesActivityAndSharedBond() throws {
        guard let dependencies = fixture?.dependencies else { return XCTFail("fixture unavailable") }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        try dependencies.characterRepository.save(makeCharacter(id: "cascade-a"))
        try dependencies.characterRepository.save(makeCharacter(id: "cascade-b"))
        let activity = dependencies.characterActivityRepository

        try activity.save(CharacterEmotion(
            characterID: "cascade-a", moodKey: "平静", valence: .neutral,
            summary: "独处", updatedAt: now
        ))
        let bondID = CharacterSocialBond.id(for: "cascade-a", b: "cascade-b")
        try activity.save(CharacterSocialBond(
            id: bondID, firstCharacterID: "cascade-a", secondCharacterID: "cascade-b",
            kind: .friend, createdAt: now, updatedAt: now
        ))
        try activity.save(CharacterSocialEvent(
            id: "social-cascade", bondID: bondID, participantIDs: ["cascade-a", "cascade-b"],
            kind: .gathering, title: "聚会", summary: "一起吃饭",
            occurredAt: now, createdAt: now, updatedAt: now
        ))
        try activity.save(KeepsakeReference(
            id: "keep-cascade", characterID: "cascade-a", kind: .manual, sourceID: "moment-9",
            mediaAttachmentID: nil, note: "", createdAt: now, updatedAt: now
        ))

        _ = try dependencies.characterDeletionRepository.deleteCharacter(id: "cascade-a", cascadeRelatedData: true)

        XCTAssertNil(try activity.emotion(characterID: "cascade-a"))
        XCTAssertTrue(try activity.socialBonds(characterID: "cascade-b").isEmpty)
        XCTAssertTrue(try activity.socialEvents(bondID: bondID, limit: 5).isEmpty)
        XCTAssertTrue(try activity.keepsakes(characterID: "cascade-a").isEmpty)
        XCTAssertNotNil(try dependencies.characterRepository.character(id: "cascade-b"))
    }

    private func makeCharacter(id: String) -> EverlyCharacter {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return EverlyCharacter(
            id: id, name: "测试", avatarPath: nil, status: "", persona: "", scenario: "",
            firstMessage: "", exampleDialogue: "", systemPrompt: "", lorebookJSON: nil,
            alternateGreetings: [], extensionsJSON: nil, avatarStyle: "rose", isArchived: false,
            chatModelOverride: nil, ttsVoice: nil, proactiveMessagesEnabled: false,
            proactiveMinimumHours: 8, proactiveMaximumHours: 24, nextProactiveMessageAt: nil,
            momentsEnabled: false, momentMinimumHours: 8, momentMaximumHours: 24, nextMomentAt: nil,
            createdAt: now, updatedAt: now
        )
    }
}

extension AppDependencies {
    /// Disk-backed in-memory-style fixture so SwiftData persists across reopen checks.
    struct InMemoryFixture {
        let dependencies: AppDependencies
        let rootURL: URL

        @MainActor
        static func make() throws -> InMemoryFixture {
            let rootURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("EverlyCharacterActivityTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
            return InMemoryFixture(
                dependencies: try AppDependencies.inMemory(applicationSupportURL: rootURL),
                rootURL: rootURL
            )
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: rootURL)
        }
    }
}
