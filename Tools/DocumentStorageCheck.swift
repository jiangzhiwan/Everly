import Foundation
import SwiftData

@main
@MainActor
struct DocumentStorageCheck {
    private enum Failure: Error {
        case assertion(String)
    }

    private static let timestamp = Date(timeIntervalSinceReferenceDate: 800_000)

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { FileHandle.standardError.write(Data("Could not remove temporary test data.\n".utf8)) }
        }
        let location = EverlyStorageLocation(applicationSupportURL: root)
        let media = try LocalMediaStore(applicationSupportURL: location.directory)
        let legacy = try await media.save(Data("legacy".utf8), kind: .file, fileExtension: "txt")
        try seedV2(location, legacyFile: legacy)
        let original = try await media.save(Data("test body".utf8), kind: .file, fileExtension: "txt")
        let sharedImage = try await media.save(Data([1, 2, 3]), kind: .image, fileExtension: "png")
        try saveAndVerify(location, original: original, sharedImage: sharedImage)
        try await reopenAndDelete(location, media: media, original: original, legacy: legacy, sharedImage: sharedImage)
        print("Document storage: V2 migration, atomic writes, rollback, persisted metadata and shared-file deletion passed.")
    }

    private static func seedV2(_ location: EverlyStorageLocation, legacyFile: StoredMediaFile) throws {
        let schema = Schema(versionedSchema: EverlySchemaV2.self)
        let configuration = ModelConfiguration("Everly", schema: schema, url: location.database, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = container.mainContext
        context.insert(ConversationRecord(conversation: EverlyConversation(
            id: "chat", title: "Test", kind: .direct, participantIDs: ["character"],
            participantOrder: ["character"], groupReplyMode: .automatic, selectedResponderID: nil,
            generatesVoiceReplies: false, isPinned: true, lastReadAt: nil, createdAt: timestamp, updatedAt: timestamp
        )))
        context.insert(MessageRecord(message: message(id: "legacy-message", attachments: ["legacy"])))
        context.insert(AttachmentRecord(attachment: file(id: "legacy", owner: "legacy-message", media: legacyFile)))
        try context.save()
    }

    private static func saveAndVerify(
        _ location: EverlyStorageLocation, original: StoredMediaFile, sharedImage: StoredMediaFile
    ) throws {
        let container = try EverlyModelContainerFactory.make(storage: location)
        let context = container.mainContext
        let repository = SwiftDataChatMediaMessageRepository(context: context)
        let attachments = SwiftDataAttachmentRepository(context: context)
        try expect(try attachments.attachment(id: "legacy") != nil, "V2 attachment missing")
        try expect(try repository.document(attachmentID: "legacy") == nil, "Migration fabricated metadata")

        let document = file(id: "file", owner: "message", media: original, thumbnail: sharedImage.relativePath)
        let picture = EverlyAttachment(
            id: "picture", messageID: "picture-message", momentID: nil, kind: .image,
            relativePath: sharedImage.relativePath, thumbnailRelativePath: nil, mimeType: "image/png",
            transcript: nil, byteCount: sharedImage.byteCount, createdAt: timestamp
        )
        let imported = message(id: "message", attachments: [document.id])
        try rejects {
            _ = try repository.save(
                message: imported, attachments: [document],
                documents: [metadata(name: "../sample.txt")], marksRead: true
            )
        }
        var outside = document
        outside.relativePath = "Images/\(UUID().uuidString).txt"
        try rejects {
            _ = try repository.save(message: imported, attachments: [outside], documents: [metadata()], marksRead: true)
        }
        let duplicate = file(id: "legacy", owner: "message", media: original)
        try rejects {
            _ = try repository.save(
                message: message(id: "message", attachments: [document.id, duplicate.id]),
                attachments: [document, duplicate],
                documents: [metadata(), metadata(id: duplicate.id)], marksRead: true
            )
        }
        try expect(try attachments.attachment(id: document.id) == nil, "First attachment survived a failed transaction")
        try expect(try context.fetchCount(FetchDescriptor<MessageRecord>()) == 1, "Failed import left a message")
        try expect(try context.fetchCount(FetchDescriptor<DocumentAttachmentRecord>()) == 0, "Failed import left metadata")

        let updated = try repository.save(
            message: imported, attachments: [document], documents: [metadata()], marksRead: true
        )
        try expect(updated.isPinned && updated.lastReadAt == imported.updatedAt, "Conversation update lost data")
        _ = try repository.save(
            message: message(id: "picture-message", attachments: [picture.id]),
            attachments: [picture], marksRead: false
        )
    }

    private static func reopenAndDelete(
        _ location: EverlyStorageLocation, media: LocalMediaStore,
        original: StoredMediaFile, legacy: StoredMediaFile, sharedImage: StoredMediaFile
    ) async throws {
        let container = try EverlyModelContainerFactory.make(storage: location)
        let context = container.mainContext
        let repository = SwiftDataChatMediaMessageRepository(context: context)
        let deletion = SwiftDataChatContentDeletionRepository(context: context)
        let local = SwiftDataLocalDataRepository(context: context)
        let service = LocalDataService(
            repository: local,
            modelConfigurationRepository: SwiftDataModelConfigurationRepository(context: context),
            mediaStore: media
        )
        try expect(try repository.document(attachmentID: "file") == metadata(), "File metadata did not survive reopen")
        let usage = try await service.usage()
        try expect(usage.files > original.byteCount + legacy.byteCount, "Metadata missing from file usage")

        let plan = try deletion.makePlan(scope: .attachments(["file"]))
        try expect(plan.mediaRelativePaths == [original.relativePath], "Retained image was scheduled for chat deletion")
        let staged = try await media.stageDeletion(relativePaths: plan.mediaRelativePaths.sorted())
        let originalPath = original.relativePath
        let aliasPath = originalPath.replacingOccurrences(of: ".txt", with: ".TXT")
        try expect(aliasPath != originalPath, "Fixture did not create a case alias")
        let newReference = EverlyAttachment(
            id: "new-reference", messageID: nil, momentID: nil, kind: .file,
            relativePath: aliasPath, thumbnailRelativePath: nil, mimeType: "text/plain",
            transcript: nil, byteCount: original.byteCount, createdAt: timestamp
        )
        let attachmentRepository = SwiftDataAttachmentRepository(context: context)
        try attachmentRepository.save(newReference)
        try rejects { try deletion.apply(plan, updating: nil) }
        try expect(try repository.document(attachmentID: "file") == metadata(), "Stale plan deleted active metadata")
        // Reopen both stores before recovering; the stale plan never committed.
        try await recoverPendingDeletions(location)
        try expect(try await media.pendingDeletionTransactions().isEmpty, "Pre-commit deletion was not rolled back")
        try expect(try await media.data(for: original.relativePath) == Data("test body".utf8), "Rollback lost document")
        try await media.commitDeletion(staged)
        try attachmentRepository.deleteAttachment(id: newReference.id)

        let filePlan = try local.makeDeletionPlan(categories: [.files], deletesAllBusinessData: false)
        try expect(filePlan.mediaRelativePaths == [original.relativePath, legacy.relativePath], "File cleanup scoped paths incorrectly")
        try await service.clear(categories: [.files], deletesAllBusinessData: false)
        try expect(try context.fetchCount(FetchDescriptor<DocumentAttachmentRecord>()) == 0, "File cleanup left document metadata")
        try expect(try await service.usage().files == 0, "File cleanup left counted file contents")
        let conversations = SwiftDataConversationRepository(context: context)
        let remaining = try conversations.fetchMessages(conversationID: "chat")
        try expect(remaining.first(where: { $0.id == "message" })?.attachmentIDs == [], "Deleted file still linked")
        try expect(remaining.first(where: { $0.id == "picture-message" })?.attachmentIDs == ["picture"], "Unrelated chat link removed")
        try expect(try await media.data(for: sharedImage.relativePath) == Data([1, 2, 3]), "Shared image was removed")

        let lastLink = try deletion.makePlan(scope: .attachments(["picture"]))
        try expect(lastLink.mediaRelativePaths == [sharedImage.relativePath], "Last file reference could not be cleaned up")
        _ = try await media.stageDeletion(relativePaths: lastLink.mediaRelativePaths.sorted())
        try deletion.apply(lastLink, updating: nil)
        try await recoverPendingDeletions(location)
        try expect(try await media.storageUsage(kind: .image) == 0, "Post-commit deletion was not recovered")
    }

    private static func recoverPendingDeletions(_ location: EverlyStorageLocation) async throws {
        let reopened = try EverlyModelContainerFactory.make(storage: location)
        let context = reopened.mainContext
        let service = LocalDataService(
            repository: SwiftDataLocalDataRepository(context: context),
            modelConfigurationRepository: SwiftDataModelConfigurationRepository(context: context),
            mediaStore: try LocalMediaStore(applicationSupportURL: location.directory)
        )
        try await service.recoverPendingDeletions()
    }

    private static func metadata(id: String = "file", name: String = "sample.txt") -> DocumentAttachmentMetadata {
        DocumentAttachmentMetadata(attachmentID: id, originalFilename: name, format: .plainText, importedAt: timestamp)
    }

    private static func file(id: String, owner: String, media: StoredMediaFile, thumbnail: String? = nil) -> EverlyAttachment {
        EverlyAttachment(
            id: id, messageID: owner, momentID: nil, kind: .file, relativePath: media.relativePath,
            thumbnailRelativePath: thumbnail, mimeType: "text/plain", transcript: nil,
            byteCount: media.byteCount, createdAt: timestamp
        )
    }

    private static func message(id: String, attachments: [String]) -> EverlyMessage {
        EverlyMessage(
            id: id, conversationID: "chat", senderID: "user", senderName: "Test",
            role: .user, text: "", status: .sent, errorCode: nil, attachmentIDs: attachments,
            replacesMessageID: nil, createdAt: timestamp, updatedAt: timestamp
        )
    }

    private static func rejects(_ operation: () throws -> Void) throws {
        do {
            try operation()
            throw Failure.assertion("Expected import rejection")
        } catch EverlyError.persistenceFailed {}
    }

    private static func expect(_ value: Bool, _ reason: String) throws {
        guard value else { throw Failure.assertion(reason) }
    }
}
