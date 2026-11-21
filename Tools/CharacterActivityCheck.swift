import Foundation
import SwiftData

@main
@MainActor
struct CharacterActivityCheck {
    private enum Failure: Error { case assertion(String) }
    private static let now = Date(timeIntervalSinceReferenceDate: 800_000)

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { FileHandle.standardError.write(Data("Could not remove temporary test data.\n".utf8)) }
        }
        let storage = EverlyStorageLocation(applicationSupportURL: root)
        try seedV7(storage)
        try exercise(storage)
        try verifyReopen(storage)
        try verifyDeletionContracts(storage: storage)
        print("Character activity storage: V7 migration, emotions, life events, social bonds, keepsakes, usage tallies and deletion contracts passed.")
    }

    private static func seedV7(_ storage: EverlyStorageLocation) throws {
        try FileManager.default.createDirectory(at: storage.directory, withIntermediateDirectories: true)
        let schema = Schema(versionedSchema: EverlySchemaV7.self)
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
        try context.save()
    }

    private static func exercise(_ storage: EverlyStorageLocation) throws {
        let container = try EverlyModelContainerFactory.make(storage: storage)
        let context = container.mainContext
        let activity = SwiftDataCharacterActivityRepository(context: context)
        let usage = SwiftDataResourceUsageRepository(context: context)

        // Emotion: one current state per character; invalid input rejected.
        try activity.save(CharacterEmotion(characterID: "one", moodKey: "期待", valence: .positive, summary: "为明天的小旅行做准备", updatedAt: now))
        try activity.save(CharacterEmotion(characterID: "one", moodKey: "安心", valence: .neutral, summary: "读过日记后平静下来", updatedAt: now.addingTimeInterval(60)))
        try expect(try activity.emotion(characterID: "one")?.moodKey == "安心", "Emotion upsert kept the stale state")
        try rejects {
            try activity.save(CharacterEmotion(characterID: "ghost", moodKey: "无", valence: .neutral, summary: "", updatedAt: now))
        }
        try rejects {
            try activity.save(CharacterEmotion(characterID: "one", moodKey: String(repeating: "长", count: 200), valence: .neutral, summary: "", updatedAt: now))
        }

        // Life events: bounded, ordered, upsert by stable id.
        let daily = CharacterLifeEvent(
            id: "life-1", characterID: "one", kind: .daily, title: "晨跑", summary: "公园里遇到熟悉的摊主",
            sourceMomentID: nil, occurredAt: now, createdAt: now, updatedAt: now
        )
        try activity.save(daily)
        let milestone = CharacterLifeEvent(
            id: "life-2", characterID: "one", kind: .milestone, title: "完成第一幅画", summary: "把画送给了朋友",
            sourceMomentID: nil, occurredAt: now.addingTimeInterval(3_600), createdAt: now, updatedAt: now
        )
        try activity.save(milestone)
        try activity.save(CharacterLifeEvent(
            id: "life-1", characterID: "one", kind: .daily, title: "晨跑（修改）", summary: "补充了路线",
            sourceMomentID: nil, occurredAt: now, createdAt: now, updatedAt: now.addingTimeInterval(120)
        ))
        let events = try activity.lifeEvents(characterID: "one", limit: 10)
        try expect(events.count == 2, "Life-event upsert created a duplicate")
        try expect(events.first?.title == "完成第一幅画", "Life events are not ordered by occurrence")
        try rejects {
            try activity.save(CharacterLifeEvent(
                id: "life-3", characterID: "ghost", kind: .daily, title: "无效", summary: "",
                sourceMomentID: nil, occurredAt: now, createdAt: now, updatedAt: now
            ))
        }

        // Social bonds: deterministic id, both directions, no self bonds.
        let bondID = CharacterSocialBond.id(for: "one", b: "two")
        let bond = CharacterSocialBond(
            id: bondID, firstCharacterID: "one", secondCharacterID: "two",
            kind: .friend, createdAt: now, updatedAt: now
        )
        try activity.save(bond)
        try expect(try activity.socialBonds(characterID: "two").map(\.id) == [bondID], "Bond is not visible from the other side")
        try rejects {
            try activity.save(CharacterSocialBond(
                id: CharacterSocialBond.id(for: "one", b: "one"), firstCharacterID: "one",
                secondCharacterID: "one", kind: .friend, createdAt: now, updatedAt: now
            ))
        }
        let socialEvent = CharacterSocialEvent(
            id: "social-1", bondID: bondID, participantIDs: ["one", "two"], kind: .cooperation,
            title: "一起策划画展", summary: "分工与日期已定", occurredAt: now, createdAt: now, updatedAt: now
        )
        try activity.save(socialEvent)
        try expect(try activity.socialEvents(bondID: bondID, limit: 10).count == 1, "Social event did not persist")
        try rejects {
            try activity.save(CharacterSocialEvent(
                id: "social-2", bondID: "missing", participantIDs: ["one", "two"], kind: .gathering,
                title: "无效", summary: "", occurredAt: now, createdAt: now, updatedAt: now
            ))
        }

        // Keepsakes: reference validation, media binding.
        let keepsake = KeepsakeReference(
            id: "keep-1", characterID: "one", kind: .manual, sourceID: "moment-1",
            mediaAttachmentID: nil, note: "第一幅画的日子", createdAt: now, updatedAt: now
        )
        try activity.save(keepsake)
        try rejects {
            try activity.save(KeepsakeReference(
                id: "keep-2", characterID: "one", kind: .media, sourceID: "x",
                mediaAttachmentID: "missing-attachment", note: "", createdAt: now, updatedAt: now
            ))
        }
        try expect(try activity.keepsakes(characterID: "one").count == 1, "Keepsake did not persist")
        try expect(try activity.keepsakes(characterID: nil).count == 1, "Global keepsake listing failed")

        // Usage tallies: accumulate per stable id, prune to the cap, reject noise.
        let dayKey = "2026-11-20"
        try usage.record(ResourceUsageRecord(
            id: "usage:chat:2026-11-20", characterID: "one", kind: .chatRequest,
            requestCount: 3, inputTokenCount: 900, outputTokenCount: 300, mediaCount: 0,
            dayKey: dayKey, createdAt: now, updatedAt: now
        ))
        try usage.record(ResourceUsageRecord(
            id: "usage:chat:2026-11-20", characterID: "one", kind: .chatRequest,
            requestCount: 2, inputTokenCount: 600, outputTokenCount: 200, mediaCount: 0,
            dayKey: dayKey, createdAt: now, updatedAt: now.addingTimeInterval(60)
        ))
        let tallies = try usage.usage(dayKey: dayKey)
        try expect(tallies.count == 1, "Usage tallies did not merge per day")
        try expect(tallies.first?.requestCount == 5, "Usage tally lost counts")
        try rejects {
            try usage.record(ResourceUsageRecord(
                id: "usage:zero", characterID: nil, kind: .chatRequest,
                requestCount: 0, inputTokenCount: 0, outputTokenCount: 0, mediaCount: 0,
                dayKey: dayKey, createdAt: now, updatedAt: now
            ))
        }
    }

    private static func verifyReopen(_ storage: EverlyStorageLocation) throws {
        let container = try EverlyModelContainerFactory.make(storage: storage)
        let context = container.mainContext
        let activity = SwiftDataCharacterActivityRepository(context: context)
        let usage = SwiftDataResourceUsageRepository(context: context)
        try expect(try activity.emotion(characterID: "one")?.valence == .neutral, "Emotion did not survive reopen")
        try expect(try activity.lifeEvents(characterID: "one", limit: 10).count == 2, "Life events lost on reopen")
        try expect(try activity.socialBonds(characterID: "two").count == 1, "Bond lost on reopen")
        try expect(try activity.keepsakes(characterID: nil).count == 1, "Keepsake lost on reopen")
        try expect(try usage.usage(dayKey: "2026-11-20").first?.requestCount == 5, "Usage tally lost on reopen")
        try activity.deleteLifeEvent(id: "life-2")
        try expect(try activity.lifeEvents(characterID: "one", limit: 10).count == 1, "Life event deletion failed")
    }

    private static func verifyDeletionContracts(storage storageLocation: EverlyStorageLocation) throws {
        let container = try EverlyModelContainerFactory.make(storage: storageLocation)
        let context = container.mainContext
        let activity = SwiftDataCharacterActivityRepository(context: context)

        // Character cascade removes the deleted character's activity and shared bond.
        _ = try SwiftDataCharacterDeletionRepository(context: context).deleteCharacter(id: "one", cascadeRelatedData: true)
        try expect(try activity.emotion(characterID: "one") == nil, "Cascade kept the deleted character's emotion")
        try expect(try activity.lifeEvents(characterID: "one", limit: 10).isEmpty, "Cascade kept life events")
        try expect(try activity.socialBonds(characterID: "two").isEmpty, "Cascade kept the shared bond")
        try expect(try activity.keepsakes(characterID: "one").isEmpty, "Cascade kept keepsakes")
        try expect(try context.fetchCount(FetchDescriptor<CharacterRecord>()) == 1, "Cascade removed the wrong character")

        // Category cleanup covers the remaining character's records.
        context.insert(CharacterEmotionRecord(
            emotion: CharacterEmotion(characterID: "two", moodKey: "平静", valence: .neutral, summary: "独处", updatedAt: now),
            createdAt: now
        ))
        try context.save()
        let operations = SwiftDataLocalDataRepository(context: context)
        try operations.apply(operations.makeDeletionPlan(categories: [.memories], deletesAllBusinessData: false))
        try expect(try activity.emotion(characterID: "two") == nil, "Category cleanup left an emotion record")

        context.insert(KeepsakeReferenceRecord(keepsake: KeepsakeReference(
            id: "keep-3", characterID: "two", kind: .manual, sourceID: "moment-2",
            mediaAttachmentID: nil, note: "", createdAt: now, updatedAt: now
        )))
        try context.save()
        try operations.apply(operations.makeDeletionPlan(categories: [.moments], deletesAllBusinessData: false))
        try expect(try activity.keepsakes(characterID: nil).isEmpty, "Category cleanup left a keepsake")

        try SwiftDataResourceUsageRepository.clear(in: context)
        try expect(try context.fetchCount(FetchDescriptor<ResourceUsageTallyRecord>()) == 0, "Full cleanup left usage tallies")
    }

    private static func rejects(_ operation: () throws -> Void) throws {
        do {
            try operation()
            throw Failure.assertion("Unexpected successful operation")
        } catch EverlyError.invalidInput {}
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure.assertion(message) }
    }
}
