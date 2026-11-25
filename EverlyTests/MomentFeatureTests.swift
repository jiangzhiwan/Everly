import Foundation
import ImageIO
import SwiftData
import XCTest
@testable import Everly

@MainActor
final class MomentFeatureTests: XCTestCase {
    func testLiveProviderPublishesMomentFromApprovedLifeContext() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let baseURL = environment["EVERLY_LIVE_TEST_BASE_URL"],
              let modelName = environment["EVERLY_LIVE_TEST_MODEL"] else {
            throw XCTSkip("Configure the opt-in loopback chat provider.")
        }
        guard URLComponents(string: baseURL)?.host == "127.0.0.1" else {
            return XCTFail("The live test must target an isolated loopback provider.")
        }
        let fixture = try makeFixture(contentGenerator: OpenAICompatibleMomentContentGenerator(
            chatClient: BoundedChatCompletion(client: OpenAICompatibleChatClient())
        ), onDisk: true)
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        let now = Date.now
        var character = makeCharacter(id: "live-moment", name: "Iris", nextMomentAt: now.addingTimeInterval(-1))
        character.persona = "A potter who writes short English posts about a specific activity from today."
        try dependencies.characterRepository.save(character)
        try dependencies.characterActivityRepository.save(CharacterLifeEvent(
            id: "live-moment-event", characterID: character.id, kind: .daily,
            title: "Glazed a ceramic teapot", summary: "Finished the cobalt blue glaze in the pottery studio.",
            sourceMomentID: nil, occurredAt: now, createdAt: now, updatedAt: now
        ))
        try dependencies.modelConfigurationRepository.save(ModelServiceConfiguration(
            capability: .chat, baseURL: baseURL, apiKey: "", modelName: modelName,
            isEnabled: true, followsChatConfiguration: false, updatedAt: now
        ))
        let result = await dependencies.momentAutomationCoordinator.processDueMoments(at: now)
        XCTAssertEqual(result.publishedMomentCount, 1)
        let moments = try dependencies.momentRepository.fetchMoments()
        XCTAssertEqual(moments.count, 1)
        let moment = try XCTUnwrap(moments.first)
        XCTAssertEqual(moment.authorID, character.id)
        XCTAssertFalse(moment.text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{"))
        XCTAssertTrue(moment.text.localizedCaseInsensitiveContains("teapot"), "The post omitted the seeded activity.")
        XCTAssertTrue(moment.imageAttachmentIDs.isEmpty)
    }

    func testLiveProviderGeneratesAndPersistsMomentImagesInTwoScenes() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let baseURL = environment["EVERLY_LIVE_TEST_IMAGE_URL"],
              let modelName = environment["EVERLY_LIVE_TEST_IMAGE_MODEL"] else {
            throw XCTSkip("Configure the opt-in loopback image provider.")
        }
        guard URLComponents(string: baseURL)?.host == "127.0.0.1" else {
            return XCTFail("The live test must target an isolated loopback provider.")
        }
        let generator = OpenAICompatibleImageGenerator()
        let appearance = "Adult woman with short blue bob hair, round orange glasses and a yellow scarf"
        let scenes = ["Portrait inside a sunlit library", "Portrait in a market with flower stalls"]
        var previousImage: Data?
        for (index, scene) in scenes.enumerated() {
            let content = MomentContentGeneratorStub(
                post: .success(GeneratedMomentContent(text: "A photo from today", imagePrompt: scene, kind: .selfie)),
                commentText: ""
            )
            let fixture = try makeFixture(contentGenerator: content, imageGenerator: generator)
            defer { fixture.cleanup() }
            let now = Date.now
            var character = makeCharacter(id: "image-test", name: "Iris", nextMomentAt: now.addingTimeInterval(-1))
            character.identity = CharacterIdentity(age: 28, appearance: appearance)
            try fixture.dependencies.characterRepository.save(character)
            try saveChatConfiguration(fixture)
            try fixture.dependencies.modelConfigurationRepository.save(ModelServiceConfiguration(
                capability: .imageGeneration, baseURL: baseURL, apiKey: "", modelName: modelName,
                isEnabled: true, followsChatConfiguration: false, updatedAt: now
            ))
            let result = await fixture.dependencies.momentAutomationCoordinator.processDueMoments(at: now)
            XCTAssertEqual(result.publishedMomentCount, 1)
            let moment = try XCTUnwrap(fixture.dependencies.momentRepository.fetchMoments().first)
            XCTAssertEqual(moment.authorID, character.id)
            XCTAssertTrue(moment.pendingImagePrompt == nil, "The image request fell back to text.")
            let imageID = try XCTUnwrap(moment.imageAttachmentIDs.first)
            let attachment = try XCTUnwrap(fixture.dependencies.attachmentRepository.attachment(id: imageID))
            let data = try await fixture.dependencies.mediaStore.data(for: attachment.relativePath)
            XCTAssertFalse(data == previousImage)
            previousImage = data
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertGreaterThan(image.width, 0)
            XCTAssertGreaterThan(image.height, 0)
            let evidence = XCTAttachment(data: data, uniformTypeIdentifier: "public.image")
            evidence.name = "Generated scene \(index + 1)"
            evidence.lifetime = .keepAlways
            add(evidence)
        }
    }

    func testV16TimelineMigrationPreservesLegacyPostsAndPersistsExplicitKind() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) } // Temporary test store.
        let storage = EverlyStorageLocation(applicationSupportURL: root)
        try FileManager.default.createDirectory(at: storage.directory, withIntermediateDirectories: true)
        var legacy = makeMoment(id: "legacy", visibility: .privateOnly)
        legacy.mood = "平静"
        var new = makeMoment(id: "new", authorID: "moment-author", visibility: .everyone)
        new.createdAt = legacy.createdAt.addingTimeInterval(1)
        new.kind = .social
        do {
            let schema = Schema(versionedSchema: EverlySchemaV16.self)
            let config = ModelConfiguration("Everly", schema: schema, url: storage.database, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [config])
            container.mainContext.insert(MomentRecord(moment: legacy))
            try container.mainContext.save()
        }
        do {
            let container = try EverlyModelContainerFactory.make(storage: storage)
            let repository = SwiftDataMomentRepository(context: container.mainContext)
            XCTAssertEqual(try repository.moment(id: legacy.id), legacy)
            try repository.save(new)
        }
        let container = try EverlyModelContainerFactory.make(storage: storage)
        let repository = SwiftDataMomentRepository(context: container.mainContext)
        XCTAssertEqual(try repository.fetchMoments().map(\.id), [new.id, legacy.id])
        XCTAssertEqual(try repository.fetchMoments().map(\.timelineKind), [.social, .mood])
        try repository.deleteMoment(id: new.id)
        XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<MomentMetadataRecord>()), 0)
    }

    func testGeneratedMomentContextOnlyIncludesOwnApprovedSources() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let dependencies = fixture.dependencies
        let date = Date.now
        let owner = "context-owner"
        let other = "context-other"
        for id in [owner, other] {
            try dependencies.characterRepository.save(makeCharacter(id: id, name: id, nextMomentAt: nil))
            try dependencies.characterActivityRepository.save(CharacterLifeEvent(
                id: id, characterID: id, kind: .daily, title: id, summary: "", sourceMomentID: nil,
                occurredAt: date, createdAt: date, updatedAt: date
            ))
        }
        for (id, character, visibility, conversation) in [
            ("approved", owner, MemoryVisibility.shareable, nil as String?),
            ("private", owner, .internalOnly, nil),
            ("chat-bound", owner, .shareable, "private-conversation"),
            ("other-role", other, .shareable, nil)
        ] {
            try dependencies.memoryRepository.save(EverlyMemory(
                id: id, characterID: character, conversationID: conversation, kind: .event, title: id,
                detail: "Fixture", occurredAt: date, createdAt: date, updatedAt: date,
                source: .userEntry, importance: 1, visibility: visibility
            ))
        }
        try dependencies.characterActivityRepository.save(CharacterEmotion(
            characterID: owner, moodKey: "mood", valence: .positive, summary: "Private emotion reason", updatedAt: date
        ))
        try dependencies.characterActivityRepository.save(CharacterSocialBond(
            id: CharacterSocialBond.id(for: owner, b: other), firstCharacterID: other, secondCharacterID: owner,
            kind: .friend, createdAt: date, updatedAt: date
        ))
        let context = try MomentPostContextProvider(
            activity: dependencies.characterActivityRepository, memory: dependencies.memoryRepository
        ).context(for: owner, at: date)
        XCTAssertEqual(context.shareableMemories, ["approved: Fixture"])
        XCTAssertEqual(context.lifeHighlights, [owner])
        XCTAssertEqual(context.mood, .positive)
        XCTAssertEqual(context.socialRoles, ["friend"])
        XCTAssertFalse(context.promptSummary.contains("Private emotion reason"))
    }

    func testCharacterMomentScheduleCanBeConfiguredChangedAndDisabled() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        var draft = CharacterEditorDraft()
        draft.ageText = "28"
        draft.name = "知夏"
        draft.momentsEnabled = true
        draft.momentMinimumHours = 3
        draft.momentMaximumHours = 6

        let beforeCreation = Date.now
        let created = try await fixture.dependencies.characterLifecycleService.create(draft, source: .manual)
        let createdDate = try XCTUnwrap(created.nextMomentAt)
        XCTAssertEqual(created.momentMinimumHours, 3)
        XCTAssertEqual(created.momentMaximumHours, 6)
        XCTAssertGreaterThanOrEqual(createdDate, beforeCreation.addingTimeInterval(3 * 3_600))

        var unchanged = CharacterEditorDraft(character: created)
        unchanged.status = "更新状态"
        try fixture.dependencies.characterLifecycleService.saveActivity(
            characterID: created.id, preferences: unchanged.activityPreferences
        )
        let savedUnchanged = try XCTUnwrap(fixture.dependencies.characterRepository.character(id: created.id))
        XCTAssertEqual(savedUnchanged.nextMomentAt, created.nextMomentAt)

        var changed = CharacterEditorDraft(character: savedUnchanged)
        changed.momentMinimumHours = 4
        changed.momentMaximumHours = 8
        try fixture.dependencies.characterLifecycleService.saveActivity(
            characterID: created.id, preferences: changed.activityPreferences
        )
        let changedSchedule = try XCTUnwrap(fixture.dependencies.characterRepository.character(id: created.id))
        XCTAssertNotEqual(changedSchedule.nextMomentAt, created.nextMomentAt)

        var disabled = CharacterEditorDraft(character: changedSchedule)
        disabled.momentsEnabled = false
        try fixture.dependencies.characterLifecycleService.saveActivity(
            characterID: created.id, preferences: disabled.activityPreferences
        )
        let savedDisabled = try XCTUnwrap(fixture.dependencies.characterRepository.character(id: created.id))
        XCTAssertNil(savedDisabled.nextMomentAt)
    }

    func testInvalidMomentIntervalFailsBeforeAvatarMediaIsWritten() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        var draft = CharacterEditorDraft()
        draft.ageText = "28"
        draft.name = "知夏"
        draft.avatarData = pngFixture()
        draft.momentMinimumHours = 25
        draft.momentMaximumHours = 8

        do {
            _ = try await fixture.dependencies.characterLifecycleService.create(draft, source: .manual)
            XCTFail("Expected invalid moment interval")
        } catch let EverlyError.invalidInput(message) {
            XCTAssertEqual(
                message,
                AppLocalization.string("动态发布间隔需为 1 至 168 小时，且最小值不能大于最大值。")
            )
        }
        let imageUsage = try await fixture.dependencies.mediaStore.storageUsage(kind: .image)
        XCTAssertEqual(imageUsage, 0)
    }

    func testUserMomentPersistsNineImagesMetadataVisibilityBookmarkAndReply() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let viewModel = makeViewModel(fixture)
        let user = currentUser()
        let pending = try fixture.dependencies.chatImageService.prepare(pngFixture())
        let draft = MomentComposerDraft(
            text: "  今天很值得记住。  ",
            images: Array(repeating: pending, count: MomentLimits.maximumImages).enumerated().map {
                PendingChatImage(
                    id: "image-\($0.offset)",
                    originalData: $0.element.originalData,
                    thumbnailData: $0.element.thumbnailData,
                    mimeType: $0.element.mimeType,
                    fileExtension: $0.element.fileExtension
                )
            },
            visibility: .closeRelationships,
            city: " 上海 ",
            mood: "平静"
        )

        let momentID = try await viewModel.publish(draft: draft, currentUser: user)
        let moment = try XCTUnwrap(fixture.dependencies.momentRepository.moment(id: momentID))
        XCTAssertEqual(moment.text, "今天很值得记住。")
        XCTAssertEqual(moment.visibility, .closeRelationships)
        XCTAssertEqual(moment.city, "上海")
        XCTAssertEqual(moment.mood, "平静")
        XCTAssertEqual(moment.imageAttachmentIDs.count, MomentLimits.maximumImages)
        XCTAssertEqual(
            try fixture.dependencies.attachmentRepository.fetchAttachments(momentID: momentID).count,
            MomentLimits.maximumImages
        )

        try viewModel.toggleBookmark(momentID: momentID, currentUser: user)
        let rootCommentID = try viewModel.addComment(
            "第一条评论",
            momentID: momentID,
            replyingTo: nil,
            currentUser: user
        )
        let replyID = try viewModel.addComment(
            "继续回复",
            momentID: momentID,
            replyingTo: rootCommentID,
            currentUser: user
        )
        XCTAssertThrowsError(try viewModel.addComment(
            "二级回复", momentID: momentID, replyingTo: replyID, currentUser: user
        ))
        viewModel.load(currentUser: user)

        let summary = try XCTUnwrap(viewModel.moments.first)
        XCTAssertTrue(summary.bookmarkedByCurrentUser)
        XCTAssertEqual(summary.comments.count, 2)
        XCTAssertEqual(summary.comments.last?.replyingToAuthorName, user.name)
        let originalImage = try await viewModel.imageData(
            attachmentID: moment.imageAttachmentIDs[0],
            thumbnail: false
        )
        XCTAssertEqual(originalImage, pngFixture())
    }

    func testMoreThanNineImagesIsRejectedWithoutWritingMedia() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let viewModel = makeViewModel(fixture)
        let image = try fixture.dependencies.chatImageService.prepare(pngFixture())
        let images = (0...MomentLimits.maximumImages).map { index in
            PendingChatImage(
                id: "too-many-\(index)",
                originalData: image.originalData,
                thumbnailData: image.thumbnailData,
                mimeType: image.mimeType,
                fileExtension: image.fileExtension
            )
        }

        do {
            _ = try await viewModel.publish(
                draft: MomentComposerDraft(text: "超出上限", images: images),
                currentUser: currentUser()
            )
            XCTFail("Expected image limit validation")
        } catch let EverlyError.invalidInput(message) {
            XCTAssertEqual(message, AppLocalization.string("每条动态最多添加 9 张照片。"))
        }
        XCTAssertEqual(try fixture.dependencies.momentRepository.fetchMoments(), [])
        let imageUsage = try await fixture.dependencies.mediaStore.storageUsage(kind: .image)
        XCTAssertEqual(imageUsage, 0)
    }

    func testVisibilityControlsEligibleCharacterInteractions() async throws {
        let fixture = try makeFixture(planner: DeterministicMomentPlanner(kind: .comments))
        defer { fixture.cleanup() }
        let close = makeCharacter(id: "close", name: "亲密角色", nextMomentAt: nil)
        let friend = makeCharacter(id: "friend", name: "朋友角色", nextMomentAt: nil)
        try fixture.dependencies.characterRepository.save(close)
        try fixture.dependencies.characterRepository.save(friend)
        try confirmMomentRelationship(.lover, characterID: close.id, in: fixture)
        try fixture.dependencies.memoryRepository.save(EverlyRelationship(
            id: "relationship-friend",
            characterID: friend.id,
            stage: .bestFriend,
            closeness: 95,
            updatedAt: .now
        ))
        try saveChatConfiguration(fixture)

        let everyone = makeMoment(id: "everyone", visibility: .everyone)
        let closeOnly = makeMoment(id: "close-only", visibility: .closeRelationships)
        let privateOnly = makeMoment(id: "private", visibility: .privateOnly)
        try fixture.dependencies.momentRepository.save(everyone)
        try fixture.dependencies.momentRepository.save(closeOnly)
        try fixture.dependencies.momentRepository.save(privateOnly)

        let everyoneResult = await fixture.dependencies.momentAutomationCoordinator.processInteractions(
            momentID: everyone.id,
            triggeredByCommentID: nil,
            at: .now
        )
        let closeResult = await fixture.dependencies.momentAutomationCoordinator.processInteractions(
            momentID: closeOnly.id,
            triggeredByCommentID: nil,
            at: .now
        )
        let privateResult = await fixture.dependencies.momentAutomationCoordinator.processInteractions(
            momentID: privateOnly.id,
            triggeredByCommentID: nil,
            at: .now
        )

        XCTAssertEqual(everyoneResult.interactionCount, 2)
        XCTAssertEqual(
            Set(try fixture.dependencies.momentRepository.fetchComments(momentID: everyone.id).map(\.authorID)),
            Set([close.id, friend.id])
        )
        XCTAssertEqual(closeResult.interactionCount, 1)
        XCTAssertEqual(
            try fixture.dependencies.momentRepository.fetchComments(momentID: closeOnly.id).map(\.authorID),
            [close.id]
        )
        XCTAssertEqual(privateResult.interactionCount, 0)

        let directedReply = EverlyMomentComment(
            id: "targeted", momentID: closeOnly.id, authorID: EverlyUserProfile.currentUserID,
            text: "Would you reply?", replyingToCommentID: nil, replyingToAuthorID: friend.id, createdAt: .now
        )
        try fixture.dependencies.momentRepository.save(directedReply)
        let directedResult = await fixture.dependencies.momentAutomationCoordinator.processInteractions(
            momentID: closeOnly.id, triggeredByCommentID: directedReply.id, at: .now
        )
        XCTAssertEqual(directedResult.interactionCount, 0)
    }

    func testPausedRelationshipDiscardsInFlightCommentAndSkipsNewUserMoment() async throws {
        let generator = MomentContentGeneratorStub(
            post: .success(GeneratedMomentContent(text: "动态正文", imagePrompt: nil)),
            commentText: "延迟评论",
            commentDelay: .milliseconds(200)
        )
        let fixture = try makeFixture(
            contentGenerator: generator,
            planner: DeterministicMomentPlanner(kind: .comments)
        )
        defer { fixture.cleanup() }
        let character = makeCharacter(id: "moment-pause", name: "在途角色", nextMomentAt: nil)
        try fixture.dependencies.characterRepository.save(character)
        try confirmMomentRelationship(.partner, characterID: character.id, in: fixture)
        try saveChatConfiguration(fixture)
        let moment = makeMoment(id: "in-flight-moment", visibility: .closeRelationships)
        let later = makeMoment(id: "later-moment", visibility: .everyone)
        try fixture.dependencies.momentRepository.save(moment)
        try fixture.dependencies.momentRepository.save(later)
        let coordinator = fixture.dependencies.momentAutomationCoordinator

        let processing = Task {
            await coordinator.processInteractions(momentID: moment.id, triggeredByCommentID: nil, at: .now)
        }
        for _ in 0..<100 {
            if await generator.commentCallCount() == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let initialCalls = await generator.commentCallCount()
        XCTAssertEqual(initialCalls, 1)
        try fixture.dependencies.confirmedRelationshipRepository.apply(
            .userControl(.pause), characterID: character.id, at: .now
        )
        let stale = await processing.value
        XCTAssertEqual(stale.interactionCount, 0)
        XCTAssertTrue(try fixture.dependencies.momentRepository.fetchComments(momentID: moment.id).isEmpty)
        let skipped = await coordinator.processInteractions(momentID: later.id, triggeredByCommentID: nil, at: .now)
        XCTAssertEqual(skipped.interactionCount, 0)
        let finalCalls = await generator.commentCallCount()
        XCTAssertEqual(finalCalls, 1)
    }

    private func confirmMomentRelationship(_ kind: RelationshipKind, characterID: String, in fixture: MomentFixture) throws {
        let repository = fixture.dependencies.confirmedRelationshipRepository
        let proposal = UUID()
        try repository.apply(.propose(id: proposal, kind: kind, by: .user), characterID: characterID, at: .now)
        try repository.apply(.respond(proposalID: proposal, accept: true, by: .character), characterID: characterID, at: .now)
    }

    func testDueCharacterMomentUsesOverrideAndPublishesTextWhenImageModelMissing() async throws {
        let appearance = "Short black hair and round amber glasses"
        let scene = "Portrait in a sunlit library"
        let generator = MomentContentGeneratorStub(
            post: .success(GeneratedMomentContent(text: "角色近况", imagePrompt: scene, kind: .selfie)),
            commentText: "角色评论"
        )
        let images = MomentImageGeneratorStub(behavior: .success(pngFixture()))
        let fixture = try makeFixture(contentGenerator: generator, imageGenerator: images)
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var character = makeCharacter(
            id: "poster",
            name: "发布者",
            nextMomentAt: now.addingTimeInterval(-1)
        )
        character.chatModelOverride = "character-model"
        character.identity = CharacterIdentity(age: 28, appearance: appearance)
        try fixture.dependencies.characterRepository.save(character)
        try saveChatConfiguration(fixture)

        let result = await fixture.dependencies.momentAutomationCoordinator.processDueMoments(at: now)

        XCTAssertEqual(result.publishedMomentCount, 1)
        let moment = try XCTUnwrap(fixture.dependencies.momentRepository.fetchMoments().first)
        XCTAssertEqual(moment.text, "角色近况")
        XCTAssertEqual(moment.authorID, character.id)
        XCTAssertEqual(moment.imageAttachmentIDs, [])
        let pendingPrompt = try XCTUnwrap(moment.pendingImagePrompt)
        XCTAssertTrue(pendingPrompt.contains(scene))
        XCTAssertTrue(pendingPrompt.contains("Depict this character. Fixed appearance: \(appearance)"))
        try saveImageConfiguration(fixture)
        try await fixture.dependencies.momentImageRetry.retry(momentID: moment.id)
        let requests = await images.prompts
        XCTAssertEqual(requests, [pendingPrompt])
        let retried = try XCTUnwrap(fixture.dependencies.momentRepository.moment(id: moment.id))
        XCTAssertEqual(retried.text, moment.text)
        XCTAssertEqual(retried.createdAt, moment.createdAt)
        XCTAssertEqual(retried.imageAttachmentIDs.count, 1)
        XCTAssertNil(retried.pendingImagePrompt)
        XCTAssertEqual(try fixture.dependencies.momentRepository.fetchMoments().count, 1)
        let postModels = await generator.postModels()
        XCTAssertEqual(postModels, ["character-model"])
        XCTAssertGreaterThan(try XCTUnwrap(
            fixture.dependencies.characterRepository.character(id: character.id)?.nextMomentAt
        ), now)
    }

    func testGeneratedMomentStoresOneImageAndImageFailureFallsBackToText() async throws {
        let content = MomentContentGeneratorStub(
            post: .success(GeneratedMomentContent(text: "带图近况", imagePrompt: "明亮房间")),
            commentText: "评论"
        )
        let success = try makeFixture(
            contentGenerator: content,
            imageGenerator: MomentImageGeneratorStub(behavior: .success(pngFixture()))
        )
        defer { success.cleanup() }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        try success.dependencies.characterRepository.save(
            makeCharacter(id: "image-success", name: "配图角色", nextMomentAt: now.addingTimeInterval(-1))
        )
        try saveChatConfiguration(success)
        try saveImageConfiguration(success)

        _ = await success.dependencies.momentAutomationCoordinator.processDueMoments(at: now)
        let generated = try XCTUnwrap(success.dependencies.momentRepository.fetchMoments().first)
        XCTAssertEqual(generated.imageAttachmentIDs.count, 1)
        XCTAssertEqual(try success.dependencies.attachmentRepository.fetchAttachments(momentID: generated.id).count, 1)

        let failed = try makeFixture(
            contentGenerator: content,
            imageGenerator: MomentImageGeneratorStub(behavior: .failure)
        )
        defer { failed.cleanup() }
        try failed.dependencies.characterRepository.save(
            makeCharacter(id: "image-failure", name: "降级角色", nextMomentAt: now.addingTimeInterval(-1))
        )
        try saveChatConfiguration(failed)
        try saveImageConfiguration(failed)

        let failedResult = await failed.dependencies.momentAutomationCoordinator.processDueMoments(at: now)
        XCTAssertEqual(failedResult.publishedMomentCount, 1)
        XCTAssertEqual(try failed.dependencies.momentRepository.fetchMoments().first?.imageAttachmentIDs, [])
        XCTAssertEqual(try failed.dependencies.momentRepository.fetchMoments().first?.pendingImagePrompt, "明亮房间")
        let failedImageUsage = try await failed.dependencies.mediaStore.storageUsage(kind: .image)
        XCTAssertEqual(failedImageUsage, 0)
    }

    func testConcurrentDueChecksAndRepeatedDueDatePublishOnlyOnceAcrossReopen() async throws {
        let generator = MomentContentGeneratorStub(
            post: .delayed(GeneratedMomentContent(text: "只发一次", imagePrompt: nil)),
            commentText: "评论"
        )
        let fixture = try makeFixture(contentGenerator: generator, onDisk: true)
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let character = makeCharacter(id: "once", name: "一次角色", nextMomentAt: now.addingTimeInterval(-1))
        try fixture.dependencies.characterRepository.save(character)
        try saveChatConfiguration(fixture)

        async let first = fixture.dependencies.momentAutomationCoordinator.processDueMoments(at: now)
        async let second = fixture.dependencies.momentAutomationCoordinator.processDueMoments(at: now)
        let results = await (first, second)
        XCTAssertEqual(results.0, results.1)
        XCTAssertEqual(try fixture.dependencies.momentRepository.fetchMoments().count, 1)

        var dueAgain = try XCTUnwrap(fixture.dependencies.characterRepository.character(id: character.id))
        dueAgain.nextMomentAt = now.addingTimeInterval(-1)
        try fixture.dependencies.characterRepository.save(dueAgain)
        let storage = EverlyStorageLocation(applicationSupportURL: fixture.rootURL)
        let reopened = try AppDependencies(
            modelContainer: EverlyModelContainerFactory.make(storage: storage),
            mediaStore: LocalMediaStore(applicationSupportURL: storage.directory),
            momentContentGenerator: generator,
            momentInteractionPlanner: DeterministicMomentPlanner(kind: .none)
        )
        let repeated = await reopened.momentAutomationCoordinator.processDueMoments(at: now.addingTimeInterval(1))
        XCTAssertEqual(repeated.publishedMomentCount, 0)
        XCTAssertEqual(try reopened.momentRepository.fetchMoments().count, 1)
        let postCallCount = await generator.postCallCount()
        XCTAssertEqual(postCallCount, 1)
    }

    func testScheduledMomentRetriesBackOffAndExhaustsAfterThreeAttempts() async throws {
        let generator = MomentContentGeneratorStub(post: .failure, commentText: "")
        let fixture = try makeFixture(contentGenerator: generator)
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let character = makeCharacter(id: "retry", name: "Sample", nextMomentAt: now)
        try fixture.dependencies.characterRepository.save(character)
        try saveChatConfiguration(fixture)
        let coordinator = fixture.dependencies.momentAutomationCoordinator

        for (seconds, expectedFailures) in [(0, 1), (59, 0), (60, 1), (179, 0), (180, 1)] {
            let result = await coordinator.processDueMoments(at: now.addingTimeInterval(TimeInterval(seconds)))
            XCTAssertEqual(result.failedAttemptCount, expectedFailures)
        }
        let exhausted = await coordinator.processDueMoments(at: now.addingTimeInterval(181))
        XCTAssertEqual(exhausted.scheduledCharacterCount, 1)
        XCTAssertEqual(exhausted.publishedMomentCount, 0)
        let calls = await generator.postCallCount()
        XCTAssertEqual(calls, 3)
        let next = try XCTUnwrap(fixture.dependencies.characterRepository.character(id: character.id)?.nextMomentAt)
        XCTAssertGreaterThan(next, now.addingTimeInterval(181))
        XCTAssertTrue(try fixture.dependencies.momentRepository.fetchMoments().isEmpty)
    }

    func testScheduledMomentCatchUpBoundAndCategoryCleanup() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<5 {
            try fixture.dependencies.characterRepository.save(makeCharacter(
                id: "due-\(index)", name: "Sample \(index)", nextMomentAt: now
            ))
        }
        try saveChatConfiguration(fixture)
        let coordinator = fixture.dependencies.momentAutomationCoordinator
        let first = await coordinator.processDueMoments(at: now)
        let second = await coordinator.processDueMoments(at: now)
        XCTAssertEqual(first.publishedMomentCount, 3)
        XCTAssertEqual(second.publishedMomentCount, 2)
        let context = fixture.dependencies.modelContainer.mainContext
        let tracker = SwiftDataLocalWorkTracker(context: context)
        let proactive = LocalWorkOccurrence(kind: .proactiveMessage, scopeID: "due-0", dueAt: now)
        guard case .acquired = try tracker.claim(proactive, at: now) else {
            return XCTFail("Proactive work was not acquired")
        }
        let local = fixture.dependencies.localDataRepository
        try local.apply(local.makeDeletionPlan(categories: [.moments], deletesAllBusinessData: false))
        let work = try context.fetch(FetchDescriptor<LocalWorkRecord>())
        XCTAssertEqual(work.map(\.id), [proactive.id])
        XCTAssertTrue(try fixture.dependencies.momentRepository.fetchMoments().isEmpty)
    }

    func testCancelledPostHoldsConcurrencySlotUntilProviderReturns() async throws {
        let generator = SuspendedMomentPostGenerator()
        let fixture = try makeFixture(contentGenerator: generator)
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var character = makeCharacter(id: "interrupted", name: "Sample", nextMomentAt: now)
        character.proactiveMessagesEnabled = true
        character.nextProactiveMessageAt = now
        try fixture.dependencies.characterRepository.save(character)
        try saveChatConfiguration(fixture)
        let coordinator = fixture.dependencies.momentAutomationCoordinator

        let original = Task { await coordinator.processDueMoments(at: now) }
        await generator.waitForRequest(1)
        coordinator.cancel()
        let proactive = await fixture.dependencies.proactiveMessageCoordinator.processDueMessages(at: now)
        XCTAssertEqual(proactive.deliveredMessageCount, 0)
        XCTAssertEqual(proactive.failedAttemptCount, 0)
        let deferred = await coordinator.processDueMoments(at: now)
        XCTAssertEqual(deferred.publishedMomentCount, 0)
        await generator.finish(1, text: "Old fixture")
        let cancelled = await original.value
        XCTAssertEqual(cancelled.publishedMomentCount, 0)
        XCTAssertTrue(try fixture.dependencies.momentRepository.fetchMoments().isEmpty)

        let replacement = Task { await coordinator.processDueMoments(at: now) }
        await generator.waitForRequest(2)
        await generator.finish(2, text: "New fixture")
        let current = await replacement.value
        XCTAssertEqual(current.publishedMomentCount, 1)
        XCTAssertEqual(try fixture.dependencies.momentRepository.fetchMoments().map(\.text), ["New fixture"])
        let context = fixture.dependencies.modelContainer.mainContext
        let record = try XCTUnwrap(context.fetch(FetchDescriptor<LocalWorkRecord>()).first {
            $0.kind == LocalWorkOccurrence.Kind.momentPost.rawValue
        })
        XCTAssertEqual(record.attemptCount, 1)
        XCTAssertEqual(record.status, LocalWorkStatus.completed.rawValue)
    }

    func testCancellationStopsQueuedInteractionsAndAllowsExplicitRetry() async throws {
        let generator = MomentContentGeneratorStub(
            post: .success(GeneratedMomentContent(text: "动态正文", imagePrompt: nil)),
            commentText: "延迟评论",
            commentDelay: .milliseconds(200)
        )
        let fixture = try makeFixture(
            contentGenerator: generator,
            planner: DeterministicMomentPlanner(kind: .comments)
        )
        defer { fixture.cleanup() }
        let character = makeCharacter(id: "queued", name: "排队角色", nextMomentAt: nil)
        try fixture.dependencies.characterRepository.save(character)
        try saveChatConfiguration(fixture)
        let moment = makeMoment(id: "queued-moment", visibility: .everyone)
        try fixture.dependencies.momentRepository.save(moment)
        let userComment = EverlyMomentComment(
            id: "queued-user-comment",
            momentID: moment.id,
            authorID: EverlyUserProfile.currentUserID,
            text: "等你回复",
            replyingToCommentID: nil,
            replyingToAuthorID: nil,
            createdAt: .now
        )
        try fixture.dependencies.momentRepository.save(userComment)

        let first = Task {
            await fixture.dependencies.momentAutomationCoordinator.processInteractions(
                momentID: moment.id,
                triggeredByCommentID: nil,
                at: .now
            )
        }
        for _ in 0..<100 {
            if await generator.commentCallCount() == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let callCountBeforeCancellation = await generator.commentCallCount()
        XCTAssertEqual(callCountBeforeCancellation, 1)
        let queued = Task {
            await fixture.dependencies.momentAutomationCoordinator.processInteractions(
                momentID: moment.id,
                triggeredByCommentID: userComment.id,
                at: .now
            )
        }
        await Task.yield()
        fixture.dependencies.momentAutomationCoordinator.cancel()

        let firstResult = await first.value
        let queuedResult = await queued.value
        XCTAssertEqual(firstResult.interactionCount, 0)
        XCTAssertEqual(queuedResult.interactionCount, 0)
        let callCountAfterCancellation = await generator.commentCallCount()
        XCTAssertEqual(callCountAfterCancellation, 1)
        XCTAssertEqual(
            try fixture.dependencies.momentRepository.fetchComments(momentID: moment.id),
            [userComment]
        )

        let retry = await fixture.dependencies.momentAutomationCoordinator.processInteractions(
            momentID: moment.id,
            triggeredByCommentID: nil,
            at: .now
        )
        XCTAssertEqual(retry.interactionCount, 1)
        let finalCallCount = await generator.commentCallCount()
        XCTAssertEqual(finalCallCount, 2)
    }

    func testInteractionLimitIsEnforcedAndCharacterPostsExcludeTheirAuthor() async throws {
        let fixture = try makeFixture(planner: DeterministicMomentPlanner(kind: .likes))
        defer { fixture.cleanup() }
        let author = makeCharacter(id: "author", name: "作者", nextMomentAt: nil)
        let peer = makeCharacter(id: "peer", name: "好友", nextMomentAt: nil)
        try fixture.dependencies.characterRepository.save(author)
        try fixture.dependencies.characterRepository.save(peer)
        let moment = makeMoment(id: "character-post", authorID: author.id, visibility: .everyone)
        try fixture.dependencies.momentRepository.save(moment)

        let first = await fixture.dependencies.momentAutomationCoordinator.processInteractions(
            momentID: moment.id,
            triggeredByCommentID: nil,
            at: .now
        )
        XCTAssertEqual(first.interactionCount, 1)
        XCTAssertEqual(
            try fixture.dependencies.momentRepository.fetchReactions(momentID: moment.id).map(\.actorID),
            [peer.id]
        )
        for id in [author.id, peer.id] {
            let memory = try XCTUnwrap(fixture.dependencies.memoryRepository.fetchMemories(characterID: id).first)
            XCTAssertEqual(memory.visibility, .internalOnly)
            XCTAssertEqual(memory.source, .momentInteraction)
            XCTAssertFalse(memory.detail.contains(moment.text))
            XCTAssertEqual(try fixture.dependencies.characterActivityRepository.emotion(characterID: id)?.valence, .positive)
        }

        let userMoment = makeMoment(id: "limit", visibility: .everyone)
        try fixture.dependencies.momentRepository.save(userMoment)
        let existing = (0..<MomentLimits.maximumCharacterActions).map { index in
            EverlyMomentComment(
                id: "existing-\(index)",
                momentID: userMoment.id,
                authorID: index.isMultiple(of: 2) ? author.id : peer.id,
                text: "已有互动",
                replyingToCommentID: nil,
                replyingToAuthorID: nil,
                createdAt: .now
            )
        }
        for comment in existing { try fixture.dependencies.momentRepository.save(comment) }
        let limited = await fixture.dependencies.momentAutomationCoordinator.processInteractions(
            momentID: userMoment.id,
            triggeredByCommentID: nil,
            at: .now
        )
        XCTAssertEqual(limited.interactionCount, 0)

        XCTAssertThrowsError(try fixture.dependencies.momentMutationRepository.save(
            MomentInteractionMutation(
                momentID: userMoment.id,
                comments: [EverlyMomentComment(
                    id: "overflow",
                    momentID: userMoment.id,
                    authorID: author.id,
                    text: "超出",
                    replyingToCommentID: nil,
                    replyingToAuthorID: nil,
                    createdAt: .now
                )],
                reactions: []
            )
        ))
    }

    func testUserInteractionWithCharacterMomentDoesNotAwardRelationshipPoints() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let character = makeCharacter(id: "relationship", name: "关系角色", nextMomentAt: nil)
        try fixture.dependencies.characterRepository.save(character)
        let moment = makeMoment(id: "relationship-post", authorID: character.id, visibility: .everyone)
        try fixture.dependencies.momentRepository.save(moment)
        let viewModel = makeViewModel(fixture)

        try viewModel.toggleLike(momentID: moment.id, currentUser: currentUser())
        _ = try viewModel.addComment(
            "我看到了",
            momentID: moment.id,
            replyingTo: nil,
            currentUser: currentUser()
        )

        XCTAssertTrue(viewModel.likedMomentIDs.contains(moment.id))
        XCTAssertEqual(try fixture.dependencies.momentRepository.fetchComments(momentID: moment.id).count, 1)
        XCTAssertNil(try fixture.dependencies.memoryRepository.fetchRelationship(characterID: character.id))
        XCTAssertEqual(
            try fixture.dependencies.confirmedRelationshipRepository.growthStage(characterID: character.id),
            .gettingToKnow
        )
    }

    private func makeFixture(
        contentGenerator: any MomentContentGenerating = MomentContentGeneratorStub(
            post: .success(GeneratedMomentContent(text: "动态正文", imagePrompt: nil)),
            commentText: "角色评论"
        ),
        imageGenerator: any ImageGenerating = MomentImageGeneratorStub(behavior: .success(pngFixture())),
        planner: any MomentInteractionPlanning = DeterministicMomentPlanner(kind: .none),
        onDisk: Bool = false
    ) throws -> MomentFixture {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyMomentTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        if onDisk {
            let storage = EverlyStorageLocation(applicationSupportURL: rootURL)
            let dependencies = try AppDependencies(
                modelContainer: EverlyModelContainerFactory.make(storage: storage),
                mediaStore: LocalMediaStore(applicationSupportURL: storage.directory),
                imageGenerator: imageGenerator,
                momentContentGenerator: contentGenerator,
                momentInteractionPlanner: planner,
                proactiveIntervalScheduler: LowerBoundMomentScheduler(),
                accountSession: AccountSessionStore(fixtureTier: .ultra)
            )
            return MomentFixture(dependencies: dependencies, rootURL: rootURL)
        }
        return MomentFixture(
            dependencies: try AppDependencies.inMemory(
                applicationSupportURL: rootURL,
                imageGenerator: imageGenerator,
                momentContentGenerator: contentGenerator,
                momentInteractionPlanner: planner,
                proactiveIntervalScheduler: LowerBoundMomentScheduler(),
                accountSession: AccountSessionStore(fixtureTier: .ultra)
            ),
            rootURL: rootURL
        )
    }

    private func makeViewModel(_ fixture: MomentFixture) -> MomentsFeatureViewModel {
        MomentsFeatureViewModel(
            momentRepository: fixture.dependencies.momentRepository,
            mutationRepository: fixture.dependencies.momentMutationRepository,
            attachmentRepository: fixture.dependencies.attachmentRepository,
            characterRepository: fixture.dependencies.characterRepository,
            imageService: fixture.dependencies.chatImageService,
            automationCoordinator: fixture.dependencies.momentAutomationCoordinator
        )
    }

    private func makeCharacter(
        id: String,
        name: String,
        nextMomentAt: Date?
    ) -> EverlyCharacter {
        EverlyCharacter(
            id: id,
            name: name,
            avatarPath: nil,
            status: "在线",
            persona: "温和真诚",
            scenario: "日常生活",
            firstMessage: "",
            exampleDialogue: "",
            systemPrompt: "",
            lorebookJSON: nil,
            alternateGreetings: [],
            extensionsJSON: nil,
            avatarStyle: AvatarStyle.rose.rawValue,
            isArchived: false,
            chatModelOverride: nil,
            ttsVoice: nil,
            proactiveMessagesEnabled: false,
            proactiveMinimumHours: 8,
            proactiveMaximumHours: 24,
            nextProactiveMessageAt: nil,
            momentsEnabled: true,
            momentMinimumHours: 8,
            momentMaximumHours: 24,
            nextMomentAt: nextMomentAt,
            createdAt: .now,
            updatedAt: .now,
            identity: CharacterIdentity(age: 28)
        )
    }

    private func makeMoment(
        id: String,
        authorID: String = EverlyUserProfile.currentUserID,
        visibility: SocialVisibility
    ) -> EverlyMoment {
        EverlyMoment(
            id: id,
            authorID: authorID,
            text: "测试动态",
            visibility: visibility,
            city: nil,
            mood: nil,
            imageAttachmentIDs: [],
            isGenerated: authorID != EverlyUserProfile.currentUserID,
            createdAt: .now,
            updatedAt: .now
        )
    }

    private func currentUser() -> PersonSummary {
        DomainPresentationMapper.currentUser(from: .empty)
    }

    private func saveChatConfiguration(_ fixture: MomentFixture) throws {
        try fixture.dependencies.modelConfigurationRepository.save(ModelServiceConfiguration(
            capability: .chat,
            baseURL: "https://example.com/v1",
            apiKey: "",
            modelName: "global-model",
            isEnabled: true,
            followsChatConfiguration: false,
            updatedAt: .now
        ))
    }

    private func saveImageConfiguration(_ fixture: MomentFixture) throws {
        try fixture.dependencies.modelConfigurationRepository.save(ModelServiceConfiguration(
            capability: .imageGeneration,
            baseURL: "https://example.com/v1",
            apiKey: "",
            modelName: "image-model",
            isEnabled: true,
            followsChatConfiguration: false,
            updatedAt: .now
        ))
    }
}

private struct MomentFixture {
    let dependencies: AppDependencies
    let rootURL: URL

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

private struct LowerBoundMomentScheduler: ProactiveIntervalScheduling {
    func nextDate(after date: Date, hours: ClosedRange<Int>) -> Date {
        date.addingTimeInterval(TimeInterval(hours.lowerBound * 3_600))
    }
}

private struct DeterministicMomentPlanner: MomentInteractionPlanning {
    enum Kind: Sendable {
        case none
        case likes
        case comments
    }

    let kind: Kind

    func plan(
        candidateIDs: [String],
        maximumActions: Int,
        prioritizesComment: Bool
    ) -> [PlannedMomentAction] {
        let selected = candidateIDs.prefix(maximumActions)
        switch kind {
        case .none:
            return []
        case .likes:
            return selected.map { .like(characterID: $0) }
        case .comments:
            return selected.map { .comment(characterID: $0) }
        }
    }
}

private actor MomentContentGeneratorStub: MomentContentGenerating {
    enum PostBehavior: Sendable {
        case success(GeneratedMomentContent)
        case delayed(GeneratedMomentContent)
        case failure
    }

    private let post: PostBehavior
    private let commentText: String
    private let commentDelay: Duration?
    private var recordedPostModels: [String] = []
    private var postCalls = 0
    private var commentCalls = 0

    init(post: PostBehavior, commentText: String, commentDelay: Duration? = nil) {
        self.post = post
        self.commentText = commentText
        self.commentDelay = commentDelay
    }

    func generatePost(
        character: EverlyCharacter,
        context: MomentPostContext,
        configuration: ModelServiceConfiguration
    ) async throws -> GeneratedMomentContent {
        postCalls += 1
        recordedPostModels.append(configuration.modelName)
        switch post {
        case .success(let content):
            return content
        case .delayed(let content):
            try await Task.sleep(for: .milliseconds(80))
            return content
        case .failure:
            throw ModelServiceError.serviceUnavailable
        }
    }

    func generateComment(
        character: EverlyCharacter,
        moment: EverlyMoment,
        replyingTo text: String?,
        configuration: ModelServiceConfiguration
    ) async throws -> String {
        commentCalls += 1
        if let commentDelay {
            try await Task.sleep(for: commentDelay)
        }
        return commentText
    }

    func postModels() -> [String] { recordedPostModels }
    func postCallCount() -> Int { postCalls }
    func commentCallCount() -> Int { commentCalls }
}

/// Deliberately returns a response after Swift Task cancellation to exercise stale callbacks.
private actor SuspendedMomentPostGenerator: MomentContentGenerating {
    private var requestCount = 0
    private var pending: [Int: CheckedContinuation<GeneratedMomentContent, Never>] = [:]
    private var requestWaiters: [Int: CheckedContinuation<Void, Never>] = [:]

    func generatePost(
        character: EverlyCharacter,
        context: MomentPostContext,
        configuration: ModelServiceConfiguration
    ) async throws -> GeneratedMomentContent {
        requestCount += 1
        return await withCheckedContinuation {
            pending[requestCount] = $0
            requestWaiters.removeValue(forKey: requestCount)?.resume()
        }
    }

    func generateComment(
        character: EverlyCharacter,
        moment: EverlyMoment,
        replyingTo text: String?,
        configuration: ModelServiceConfiguration
    ) async throws -> String {
        throw ModelServiceError.invalidResponse
    }

    func waitForRequest(_ number: Int) async {
        guard pending[number] == nil else { return }
        await withCheckedContinuation { requestWaiters[number] = $0 }
    }

    func finish(_ number: Int, text: String) {
        pending.removeValue(forKey: number)?.resume(returning: GeneratedMomentContent(text: text, imagePrompt: nil))
    }
}

private actor MomentImageGeneratorStub: ImageGenerating {
    enum Behavior: Sendable {
        case success(Data)
        case failure
    }

    private let behavior: Behavior
    private(set) var prompts: [String] = []

    init(behavior: Behavior) {
        self.behavior = behavior
    }

    func generateImage(
        configuration: ModelServiceConfiguration,
        prompt: String
    ) async throws -> GeneratedImagePayload {
        prompts.append(prompt)
        switch behavior {
        case .success(let data):
            return GeneratedImagePayload(data: data, mimeType: "image/png")
        case .failure:
            throw ModelServiceError.serviceUnavailable
        }
    }
}

private func pngFixture() -> Data {
    Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=") ?? Data()
}
