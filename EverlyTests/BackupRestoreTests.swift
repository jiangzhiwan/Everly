import CryptoKit
import Foundation
import SwiftData
import XCTest
@testable import Everly

@MainActor
final class BackupRestoreTests: XCTestCase {
    func testEncryptedRestoreUpdatesDiskRowsAndMediaWhilePreservingLocalKeyAndConsent() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) } // Isolated fixture.
        let source = try AppDependencies.inMemory(applicationSupportURL: directory.appendingPathComponent("source"))
        try source.seedChatUITestFixture()
        try source.seedMomentUITestFixture()
        let document = try await addDocument(to: source)
        let oldDate = Date.now.addingTimeInterval(-120)
        let sourceImage = Data(repeating: 20, count: 321)
        let saved = try await source.mediaStore.save(sourceImage, kind: .image, fileExtension: "png")
        var profile = EverlyUserProfile.empty
        profile.nickname = "Restored name"
        profile.avatarPath = saved.relativePath
        try source.profileRepository.save(profile)
        var settings = EverlyAppSettings.defaults
        settings.showsTranscription = false
        settings.calendarEnabled = true
        settings.healthEnabled = true
        try source.profileRepository.save(settings)
        var display = DisplayPreferences()
        display.chatTextSize = .large
        source.displayPreferencesStore.save(display)
        var automation = AutomationPreferences()
        automation.isPaused = true
        source.automationPreferencesStore.save(automation)
        try source.characterActivityRepository.save(CharacterSocialBond(
            id: CharacterSocialBond.id(for: "ui-test-character", b: "ui-moment-character"),
            firstCharacterID: "ui-test-character", secondCharacterID: "ui-moment-character",
            kind: .colleague, createdAt: oldDate, updatedAt: oldDate
        ))
        try source.momentRepository.save(.init(
            id: "bookmark-fixture", momentID: "ui-test-moment", actorID: EverlyUserProfile.currentUserID,
            kind: .bookmark, createdAt: oldDate
        ))
        let snapshot = try source.backupSnapshotRepository.snapshot()
        let password = "restore-fixture"
        let input = try await source.backupArchive.export(snapshot, password: password)
        defer { try? FileManager.default.removeItem(at: input) } // Encrypted fixture.
        let storage = EverlyStorageLocation(applicationSupportURL: directory.appendingPathComponent("target"))
        try createV17Destination(storage: storage, profileDate: oldDate)
        let media = try LocalMediaStore(applicationSupportURL: storage.directory)

        do {
            let target = try AppDependencies(modelContainer: EverlyModelContainerFactory.make(storage: storage), mediaStore: media)
            var namesake = try XCTUnwrap(snapshot.characters.first?.definition)
            namesake.id = "namesake"
            try target.characterRepository.save(namesake)
            do {
                _ = try await target.backupRestoreService.prepare(file: input, password: "wrong")
                XCTFail("Wrong password opened the backup")
            } catch let error as BackupEnvelope.Failure {
                XCTAssertEqual(error, .authenticationFailed)
            }
            let verified = try await target.backupRestoreService.prepare(file: input, password: password)
            let stagedPath = verified.mediaDirectory.appendingPathComponent(saved.relativePath)
            XCTAssertTrue(FileManager.default.fileExists(atPath: stagedPath.path))
            await target.backupRestoreService.discard(verified)
            XCTAssertFalse(FileManager.default.fileExists(atPath: stagedPath.path))
            XCTAssertEqual(try target.profileRepository.fetchProfile().nickname, "Local name")

            let imported = try await target.backupRestoreService.prepare(file: input, password: password)
            let preview = try target.backupRestoreService.summary(for: imported)
            XCTAssertGreaterThan(preview.counts.inserted, 0)
            XCTAssertEqual(preview.counts.updated, 5)
            XCTAssertEqual(preview.keylessServices, 0)
            _ = try await target.backupRestoreService.restore(imported, confirmed: preview)
            XCTAssertEqual(try target.backupRestoreService.summary(for: imported).counts.updated, 0)
            let duplicate = try target.backupRestoreService.summary(for: imported)
            XCTAssertEqual(duplicate.counts.inserted, 0)
            _ = try await target.backupRestoreService.restore(imported, confirmed: duplicate)
            await target.backupRestoreService.discard(imported)
        }

        let reopened = try AppDependencies(modelContainer: EverlyModelContainerFactory.make(storage: storage), mediaStore: media)
        try await reopened.backupRestoreService.recoverInterruptedRestore()
        XCTAssertEqual(try reopened.profileRepository.fetchProfile().nickname, "Restored name")
        let restored = try await reopened.mediaStore.data(for: saved.relativePath)
        XCTAssertEqual(restored, sourceImage)
        let configs = try reopened.modelConfigurationRepository.fetchConfigurations()
        XCTAssertEqual(configs.first?.apiKey, "local-fixture-key")
        XCTAssertEqual(configs.first?.modelName, "ui-test-model")
        let restoredSettings = try reopened.profileRepository.fetchSettings()
        XCTAssertEqual(restoredSettings.showsTranscription, false)
        XCTAssertEqual(restoredSettings.calendarEnabled, false)
        XCTAssertEqual(restoredSettings.healthEnabled, false)
        let graph = try reopened.backupSnapshotRepository.snapshot()
        XCTAssertEqual(reopened.displayPreferencesStore.read().chatTextSize, .large)
        XCTAssertTrue(reopened.automationPreferencesStore.read().isPaused)
        XCTAssertEqual(graph.characters.count, 3)
        XCTAssertEqual(graph.characters.filter { $0.definition.name == snapshot.characters.first?.definition.name }.count, 2)
        XCTAssertEqual(graph.chats.messages.count, 2)
        XCTAssertEqual(graph.timeline.moments.count, 1)
        XCTAssertEqual(graph.timeline.comments.count, 1)
        XCTAssertEqual(graph.timeline.reactions.count, 1)
        XCTAssertEqual(graph.activity.bonds.count, 1)
        XCTAssertEqual(graph.chats.extractions, [document])
        let file = try XCTUnwrap(graph.chats.attachments.first { $0.id == document.attachmentID })
        let restoredFile = try await reopened.mediaStore.data(for: file.relativePath)
        XCTAssertEqual(restoredFile, Data("Sample backup document".utf8))
        let indexScope = DocumentIndexScope(
            attachmentID: document.attachmentID, messageID: "fixture-file-message", conversationID: "ui-test-conversation"
        )
        let index = try XCTUnwrap(reopened.documentAttachmentRepository.indexSnapshot(scope: indexScope))
        XCTAssertNil(index.indexPayload)
        XCTAssertEqual(index.extraction, document)
        XCTAssertEqual(graph.relationships.memories.count, 1)
        XCTAssertEqual(graph.relationships.indicators.count, 1)
    }

    func testCallTurnAudioSurvivesEncryptedRestoreAndAudioClearKeepsBothMessages() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) } // Isolated fixture.
        let recording = try VoiceUtterance(samples: Array(repeating: 650, count: 1_600), sampleRate: 16_000).recording()
        let response = try VoiceUtterance(samples: Array(repeating: 840, count: 1_920), sampleRate: 16_000).recording()
        let speech = SynthesizedSpeech(data: response.data, mimeType: response.mimeType)
        let source = try AppDependencies.inMemory(
            applicationSupportURL: directory.appendingPathComponent("source"),
            chatCompletion: UITestingChatCompletionClient(behavior: .success),
            speechTranscriber: UITestingSpeechTranscriber(),
            speechSynthesizer: CallBackupSpeechSynthesizer(speech: speech)
        )
        try source.seedChatUITestFixture()
        try source.seedVoiceUITestFixture()
        let conversationID = "ui-test-conversation"
        let shell = AppShellViewModel(dependencies: source)
        let turns = VoiceCallConversationTurns(
            conversationID: conversationID, user: shell.currentUser, feature: shell.messagesFeature
        )
        try turns.prepare()
        try await turns.respond(to: recording) { XCTAssertEqual($0, speech) }

        let snapshot = try source.backupSnapshotRepository.snapshot()
        let callMessages = snapshot.chats.messages.filter { !$0.attachmentIDs.isEmpty }
        let userMessage = try XCTUnwrap(callMessages.first { $0.role == .user })
        let roleMessage = try XCTUnwrap(callMessages.first { $0.role == .assistant })
        XCTAssertEqual(callMessages.count, 2)
        XCTAssertEqual(userMessage.text, "UI 语音转写")
        XCTAssertEqual(roleMessage.text, "这是本地测试回复")
        XCTAssertEqual(roleMessage.senderID, "ui-test-character")

        let password = "call-backup-fixture"
        let input = try await source.backupArchive.export(snapshot, password: password)
        defer { try? FileManager.default.removeItem(at: input) } // Encrypted fixture.
        let storage = EverlyStorageLocation(applicationSupportURL: directory.appendingPathComponent("target"))
        let media = try LocalMediaStore(applicationSupportURL: storage.directory)
        do {
            let target = try AppDependencies(modelContainer: EverlyModelContainerFactory.make(storage: storage), mediaStore: media)
            _ = try await restore(input, into: target, password: password)
        }

        let reopened = try AppDependencies(modelContainer: EverlyModelContainerFactory.make(storage: storage), mediaStore: media)
        try await reopened.backupRestoreService.recoverInterruptedRestore()
        let restoredMessages = try reopened.conversationRepository.fetchMessages(conversationID: conversationID)
        var restoredAudio: [EverlyAttachment] = []
        for (message, voice, transcript) in [
            (userMessage, recording, Optional(userMessage.text)),
            (roleMessage, response, nil)
        ] {
            let restored = try XCTUnwrap(restoredMessages.first { $0.id == message.id })
            XCTAssertEqual(restored, message)
            XCTAssertEqual(restored.attachmentIDs.count, 1)
            let attachmentID = try XCTUnwrap(restored.attachmentIDs.first)
            let attachment = try XCTUnwrap(reopened.attachmentRepository.attachment(id: attachmentID))
            XCTAssertEqual(attachment.kind, .audio)
            XCTAssertEqual(attachment.messageID, message.id)
            XCTAssertEqual(attachment.mimeType, voice.mimeType)
            XCTAssertEqual(attachment.transcript, transcript)
            XCTAssertEqual(attachment.byteCount, Int64(voice.data.count))
            let bytes = try await media.data(for: attachment.relativePath)
            XCTAssertEqual(bytes, voice.data)
            restoredAudio.append(attachment)
        }

        try await reopened.localDataService.clear(categories: [.audio], deletesAllBusinessData: false)
        let survivingMessages = try reopened.conversationRepository.fetchMessages(conversationID: conversationID)
        XCTAssertEqual(survivingMessages.count, restoredMessages.count)
        for message in callMessages {
            let survivor = try XCTUnwrap(survivingMessages.first { $0.id == message.id })
            XCTAssertEqual(survivor.text, message.text)
            XCTAssertTrue(survivor.attachmentIDs.isEmpty)
        }
        for attachment in restoredAudio {
            XCTAssertNil(try reopened.attachmentRepository.attachment(id: attachment.id))
            do {
                _ = try await media.data(for: attachment.relativePath)
                XCTFail("Cleared call audio remained in the media store")
            } catch EverlyError.mediaFileMissing {
                // The audio reference and file were both removed.
            }
        }
    }

    func testInterruptedMediaCommitsReconcileAgainstDiskReferencesAndPreserveSharedFiles() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) } // Isolated fixture.
        let storage = EverlyStorageLocation(applicationSupportURL: directory.appendingPathComponent("target"))
        let media = try LocalMediaStore(applicationSupportURL: storage.directory)
        let staged = directory.appendingPathComponent("staged")
        let parent = staged.appendingPathComponent("Images")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let path = "Images/recover.png"
        let stagedFile = staged.appendingPathComponent(path)
        let contents = Data([1, 5, 8])
        try contents.write(to: stagedFile)
        let entry = BackupManifest.MediaEntry(path: path, byteCount: Int64(contents.count), sha256: Data(SHA256.hash(data: contents)))
        let existing = try await media.save(Data([9]), kind: .image, fileExtension: "png")

        do {
            let container = try EverlyModelContainerFactory.make(storage: storage)
            var profile = EverlyUserProfile.empty
            profile.avatarPath = existing.relativePath
            try SwiftDataProfileRepository(context: container.mainContext).save(profile)
            try await media.installRestoreMedia([entry], from: staged, retiring: [existing.relativePath])
            let installed = try await media.data(for: path)
            XCTAssertEqual(installed, contents)
            // Interruption after installing media and before committing the database.
        }
        do {
            let reopenedMedia = try LocalMediaStore(applicationSupportURL: storage.directory)
            let target = try AppDependencies(modelContainer: EverlyModelContainerFactory.make(storage: storage), mediaStore: reopenedMedia)
            try await target.backupRestoreService.recoverInterruptedRestore()
            do {
                _ = try await reopenedMedia.fileURL(for: path)
                XCTFail("Uncommitted media survived recovery")
            } catch let error as EverlyError {
                XCTAssertEqual(error, .mediaFileMissing)
            }
            let existingData = try await reopenedMedia.data(for: existing.relativePath)
            XCTAssertEqual(existingData, Data([9]))
            try await reopenedMedia.installRestoreMedia([entry], from: staged, retiring: [existing.relativePath])
            var committed = EverlyUserProfile.empty
            committed.avatarPath = path
            try target.profileRepository.save(committed)
            // Interruption after committing the database and before cleanup.
        }
        let reopenedMedia = try LocalMediaStore(applicationSupportURL: storage.directory)
        let target = try AppDependencies(modelContainer: EverlyModelContainerFactory.make(storage: storage), mediaStore: reopenedMedia)
        try await target.backupRestoreService.recoverInterruptedRestore()
        let restored = try await reopenedMedia.data(for: path)
        XCTAssertEqual(restored, contents)
        do {
            _ = try await reopenedMedia.fileURL(for: existing.relativePath)
            XCTFail("Retired media survived recovery")
        } catch let error as EverlyError {
            XCTAssertEqual(error, .mediaFileMissing)
        }
        // A conflicting payload cannot overwrite the live file.
        let collision = BackupManifest.MediaEntry(path: path, byteCount: 1, sha256: Data(SHA256.hash(data: Data([7]))))
        do {
            try await reopenedMedia.installRestoreMedia([collision], from: staged, retiring: [])
            XCTFail("Conflicting content overwrote local media")
        } catch LocalMediaStore.RestoreFailure.conflictingFile {
            let retained = try await reopenedMedia.data(for: path)
            XCTAssertEqual(retained, contents)
        }
    }

    func testDeletionTombstonesReachDiskAndBlockRepeatedImports() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) } // Isolated fixture.
        let source = try AppDependencies.inMemory(applicationSupportURL: directory.appendingPathComponent("source"))
        try source.seedChatUITestFixture()
        let password = "restore-fixture"
        let before = try await source.backupArchive.export(source.backupSnapshotRepository.snapshot(), password: password)
        defer { try? FileManager.default.removeItem(at: before) } // Encrypted fixture.
        let deletion = try source.localDataRepository.makeDeletionPlan(categories: [.chats], deletesAllBusinessData: false)
        try source.localDataRepository.apply(deletion)
        let after = try await source.backupArchive.export(source.backupSnapshotRepository.snapshot(), password: password)
        defer { try? FileManager.default.removeItem(at: after) } // Encrypted fixture.
        let storage = EverlyStorageLocation(applicationSupportURL: directory.appendingPathComponent("target"))
        let media = try LocalMediaStore(applicationSupportURL: storage.directory)
        do {
            let target = try AppDependencies(modelContainer: EverlyModelContainerFactory.make(storage: storage), mediaStore: media)
            _ = try await restore(before, into: target, password: password)
            XCTAssertEqual(try target.backupSnapshotRepository.snapshot().chats.messages.count, 1)
            let deleted = try await restore(after, into: target, password: password)
            XCTAssertGreaterThan(deleted.counts.deleted, 0)
        }
        let reopened = try AppDependencies(modelContainer: EverlyModelContainerFactory.make(storage: storage), mediaStore: media)
        let repeated = try await restore(before, into: reopened, password: password)
        XCTAssertEqual(repeated.counts.inserted, 0)
        let snapshot = try reopened.backupSnapshotRepository.snapshot()
        XCTAssertTrue(snapshot.chats.messages.isEmpty)
        XCTAssertTrue(snapshot.tombstones.contains { $0.table == .messages && $0.recordID == "ui-test-opening" })
    }

    private func addDocument(to source: AppDependencies) async throws -> DocumentExtraction {
        let id = "fixture-backup-file"
        let now = Date.now
        let text = "Sample backup document"
        let file = try await source.mediaStore.save(Data(text.utf8), kind: .file, fileExtension: "txt")
        let context = source.modelContainer.mainContext
        let message = EverlyMessage(
            id: "fixture-file-message", conversationID: "ui-test-conversation", senderID: EverlyUserProfile.currentUserID,
            senderName: "User", role: .user, text: "", status: .sent, errorCode: nil, attachmentIDs: [id],
            replacesMessageID: nil, createdAt: now, updatedAt: now
        )
        context.insert(MessageRecord(message: message))
        context.insert(AttachmentRecord(attachment: EverlyAttachment(
            id: id, messageID: message.id, momentID: nil, kind: .file, relativePath: file.relativePath,
            thumbnailRelativePath: nil, mimeType: "text/plain", transcript: nil, byteCount: file.byteCount, createdAt: now
        )))
        context.insert(DocumentAttachmentRecord(.init(
            attachmentID: id, originalFilename: "sample.txt", format: .plainText, importedAt: now
        )))
        let extraction = DocumentExtraction(
            attachmentID: id, version: DocumentExtractionLimits.version, format: .plainText,
            encoding: "UTF-8", chunks: [.init(ordinal: 0, position: .lines(start: 1, end: 1), text: text)], sourceUnitCount: 1
        )
        context.insert(DocumentExtractionRecord(extraction: extraction, savedAt: now))
        context.insert(DocumentIndexRecord(attachmentID: id, sourceUpdatedAt: now, payload: Data([7]), now: now))
        try context.save()
        return extraction
    }

    private func restore(_ file: URL, into target: AppDependencies, password: String) async throws -> BackupRestoreService.Summary {
        let service = target.backupRestoreService
        let prepared = try await service.prepare(file: file, password: password)
        do {
            let summary = try service.summary(for: prepared)
            let receipt = try await service.restore(prepared, confirmed: summary)
            await service.discard(prepared)
            return receipt
        } catch {
            await service.discard(prepared)
            throw error
        }
    }

    private func createV17Destination(storage: EverlyStorageLocation, profileDate: Date) throws {
        try FileManager.default.createDirectory(at: storage.directory, withIntermediateDirectories: true)
        let schema = Schema(versionedSchema: EverlySchemaV17.self)
        let config = ModelConfiguration("Everly", schema: schema, url: storage.database, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        var profile = EverlyUserProfile.empty
        profile.nickname = "Local name"
        profile.updatedAt = profileDate
        var settings = EverlyAppSettings.defaults
        settings.updatedAt = profileDate
        container.mainContext.insert(UserProfileRecord(profile: profile))
        container.mainContext.insert(AppSettingsRecord(settings: settings))
        container.mainContext.insert(ModelConfigurationRecord(configuration: .init(
            capability: .chat, baseURL: "https://example.com/v1", apiKey: "local-fixture-key", modelName: "old-model",
            isEnabled: true, followsChatConfiguration: false, updatedAt: profileDate
        )))
        try container.mainContext.save()
    }
}

private struct CallBackupSpeechSynthesizer: SpeechSynthesizing {
    let speech: SynthesizedSpeech

    func synthesize(
        configuration: ModelServiceConfiguration, text: String, voice: String
    ) async throws -> SynthesizedSpeech {
        speech
    }
}
