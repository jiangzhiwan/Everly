import Foundation
import SwiftData
import XCTest
@testable import Everly

@MainActor
final class DocumentSemanticIndexTests: XCTestCase {
    func testSemanticCheckpointRanksParaphraseAndLexicalFallbackKeepsLiteralHit() async throws {
        let chunks = (0..<145).map { index in
            let text = switch index {
            case 143: "A vault stores emergency funds."
            case 144: "Reference code ZYQ42."
            default: "Quarterly printer maintenance."
            }
            return DocumentTextChunk(ordinal: index, position: .pdf(page: index + 1, method: .textLayer), text: text)
        }
        let source = extraction(chunks)
        let actor = DocumentExcerptSelector(embedding: Embedding(revision: 1))
        let first = try await actor.indexAndSelect(snapshot: snapshot(source), question: nil, limit: 0)
        let partial = try XCTUnwrap(first.updatedIndex)
        let question = "How are savings protected?"
        let resumed = try await actor.indexAndSelect(
            snapshot: snapshot(source, index: partial), question: question, limit: 8
        )
        XCTAssertEqual(resumed.chunks.first?.ordinal, 143)
        XCTAssertEqual(resumed.chunks.count, 8)
        XCTAssertEqual(Set(resumed.chunks.map(\.ordinal)).count, 8)
        let complete = try XCTUnwrap(resumed.updatedIndex)
        let cached = try await actor.indexAndSelect(
            snapshot: snapshot(source, index: complete), question: question, limit: 8
        )
        XCTAssertNil(cached.updatedIndex)
        XCTAssertEqual(cached.chunks, resumed.chunks)
        let hybrid = try await actor.indexAndSelect(
            snapshot: snapshot(source, index: complete), question: "How are savings protected? ZYQ42", limit: 8
        )
        XCTAssertEqual(hybrid.chunks.prefix(2).map(\.ordinal), [144, 143])

        let noAssets = DocumentExcerptSelector(embedding: Embedding(revision: nil))
        let fallback = try await noAssets.indexAndSelect(
            snapshot: snapshot(source, index: complete), question: "ZYQ42", limit: 8
        )
        XCTAssertEqual(fallback.chunks.first?.ordinal, 144)
        XCTAssertNil(fallback.updatedIndex)

        for candidate in [Embedding(revision: 2), Embedding(revision: 1, dimension: 3)] {
            let changed = DocumentExcerptSelector(embedding: candidate)
            let rebuilt = try await changed.indexAndSelect(
                snapshot: snapshot(source, index: complete), question: question, limit: 8
            )
            XCTAssertNotNil(rebuilt.updatedIndex)
            XCTAssertFalse(rebuilt.chunks.contains { $0.ordinal == 143 })
        }
        let damaged = try await actor.indexAndSelect(
            snapshot: snapshot(source, index: Data([0xFF])), question: "ZYQ42", limit: 8
        )
        XCTAssertEqual(damaged.chunks.first?.ordinal, 144)
        XCTAssertNotNil(damaged.updatedIndex)
    }

    func testCancelledPassDoesNotReturnCheckpoint() async {
        let actor = DocumentExcerptSelector(embedding: Embedding(revision: 1))
        let source = snapshot(extraction([DocumentTextChunk(ordinal: 0, position: .pdf(page: 1, method: .ocr), text: "Fixture")]))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await actor.indexAndSelect(snapshot: source, question: nil, limit: 0)
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled indexing returned usable data")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    /// Asset availability is platform-dependent, so record it independently of fixture tests.
    func testSystemEmbeddingLanguageSamples() async throws {
        let samples = [
            ("en", "How do I repair a flat tire on my bicycle?",
             "Inflate the punctured bike wheel after applying a rubber patch.",
             "A violin concert begins at the opera house."),
            ("zh-Hans", "没有雨伞时如何避免被淋湿？",
             "下大雨时可以穿防水雨衣出门。",
             "天文望远镜可以观测土星的光环。"),
            ("zh-Hant", "沒有雨傘時如何避免被淋濕？",
             "下大雨時可以穿防水雨衣出門。",
             "天文望遠鏡可以觀測土星的光環。")
        ]
        let diagnostics = await Task.detached {
            let provider = NaturalLanguageDocumentEmbedding()
            return samples.map { label, query, related, unrelated -> (String, Float?, Float?) in
                guard let model = provider.model(for: related + " " + unrelated),
                      model.acceptsQuery(query),
                      let queryVector = model.vector(for: query),
                      let relatedVector = model.vector(for: related),
                      let unrelatedVector = model.vector(for: unrelated) else {
                    return ("\(label) unavailable", nil, nil)
                }
                let relatedScore = SemanticMemorySelector.cosine(queryVector, relatedVector)
                let unrelatedScore = SemanticMemorySelector.cosine(queryVector, unrelatedVector)
                let summary = "\(label) \(model.signature.model) \(model.signature.dimension) dimensions \(relatedScore) vs \(unrelatedScore)"
                return (summary, relatedScore, unrelatedScore)
            }
        }.value
        print("Document system embedding samples: \(diagnostics.map(\.0).joined(separator: ", "))")
        for (summary, related, unrelated) in diagnostics {
            if let related, let unrelated {
                XCTAssertGreaterThan(related, unrelated, summary)
            }
        }
    }

    func testV9MigrationAndDiskReopenRejectStaleAndUnauthorizedWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            // The temporary store can already have been removed by test cleanup.
            try? FileManager.default.removeItem(at: root)
        }
        let location = EverlyStorageLocation(applicationSupportURL: root)
        try FileManager.default.createDirectory(at: location.directory, withIntermediateDirectories: true)
        let earlier = extraction([
            DocumentTextChunk(ordinal: 0, position: .pdf(page: 1, method: .ocr), text: "A vault stores emergency funds.")
        ], pending: [2])
        do {
            let schema = Schema(versionedSchema: EverlySchemaV9.self)
            let configuration = ModelConfiguration("Everly", schema: schema, url: location.database, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [configuration])
            try seed(container.mainContext)
            container.mainContext.insert(DocumentExtractionRecord(extraction: earlier, savedAt: .now))
            try container.mainContext.save()
        }

        let actor = DocumentExcerptSelector(embedding: Embedding(revision: 1))
        let persisted: Data
        do {
            let container = try EverlyModelContainerFactory.make(storage: location)
            let repository = SwiftDataChatMediaMessageRepository(context: container.mainContext)
            let usage = SwiftDataLocalDataRepository(context: container.mainContext)
            let source = try XCTUnwrap(repository.indexSnapshot(scope: scope))
            XCTAssertEqual(source.extraction, earlier)
            XCTAssertNil(source.indexPayload)
            let before = try usage.usageEstimate().files
            let result = try await actor.indexAndSelect(snapshot: source, question: nil, limit: 0)
            persisted = try XCTUnwrap(result.updatedIndex)
            try repository.saveIndex(persisted, for: source)
            XCTAssertGreaterThanOrEqual(try usage.usageEstimate().files - before, Int64(persisted.count))
            try repository.saveIndex(Data([1]), for: source)
            XCTAssertEqual(try repository.indexSnapshot(scope: scope)?.indexPayload, persisted)
        }

        let container = try EverlyModelContainerFactory.make(storage: location)
        let context = container.mainContext
        let repository = SwiftDataChatMediaMessageRepository(context: context)
        let source = try XCTUnwrap(repository.indexSnapshot(scope: scope))
        XCTAssertEqual(source.indexPayload, persisted)
        XCTAssertNil(try repository.indexSnapshot(scope: DocumentIndexScope(
            attachmentID: scope.attachmentID, messageID: scope.messageID, conversationID: "another-chat"
        )))
        XCTAssertNil(try repository.indexSnapshot(scope: DocumentIndexScope(
            attachmentID: scope.attachmentID, messageID: "wrong-message", conversationID: scope.conversationID
        )))

        let continuation = extraction([
            DocumentTextChunk(ordinal: 0, position: .pdf(page: 2, method: .ocr), text: "Quarterly printer maintenance.")
        ])
        let merged = try earlier.mergingContinuation(continuation, startingOCRAt: 2)
        try repository.save(extraction: merged)
        XCTAssertFalse(try repository.isCurrentIndexSource(source))
        try repository.saveIndex(persisted, for: source)
        let fresh = try XCTUnwrap(repository.indexSnapshot(scope: scope))
        XCTAssertEqual(fresh.extraction.chunks.count, 2)
        XCTAssertTrue(fresh.extraction.pendingOCRPages.isEmpty)
        XCTAssertNil(fresh.indexPayload)
        let updated = try await actor.indexAndSelect(snapshot: fresh, question: nil, limit: 0)
        try repository.saveIndex(try XCTUnwrap(updated.updatedIndex), for: fresh)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DocumentIndexRecord>()), 1)

        let deletion = SwiftDataChatContentDeletionRepository(context: context)
        try deletion.apply(deletion.makePlan(scope: .message(
            conversationID: scope.conversationID, messageID: scope.messageID
        )), updating: nil)
        try repository.saveIndex(persisted, for: fresh)
        XCTAssertNil(try repository.indexSnapshot(scope: scope))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DocumentIndexRecord>()), 0)
    }

    func testFileCategoryAllBusinessAndCharacterCascadeRemoveIndex() async throws {
        for deletion in ["files", "all", "character"] {
            let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
            let context = container.mainContext
            try seed(context)
            let repository = SwiftDataChatMediaMessageRepository(context: context)
            try repository.save(extraction: extraction([
                DocumentTextChunk(ordinal: 0, position: .pdf(page: 1, method: .textLayer), text: "Fixture")
            ]))
            let source = try XCTUnwrap(repository.indexSnapshot(scope: scope))
            let actor = DocumentExcerptSelector(embedding: Embedding(revision: 1))
            let result = try await actor.indexAndSelect(snapshot: source, question: nil, limit: 0)
            try repository.saveIndex(try XCTUnwrap(result.updatedIndex), for: source)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<DocumentIndexRecord>()), 1)

            if deletion == "character" {
                _ = try SwiftDataCharacterDeletionRepository(context: context).deleteCharacter(id: "character", cascadeRelatedData: true)
            } else {
                let local = SwiftDataLocalDataRepository(context: context)
                try local.apply(local.makeDeletionPlan(categories: [.files], deletesAllBusinessData: deletion == "all"))
            }
            XCTAssertNil(try repository.indexSnapshot(scope: scope))
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<DocumentIndexRecord>()), 0)
        }
    }

    private let scope = DocumentIndexScope(attachmentID: "file", messageID: "message", conversationID: "chat")

    private func seed(_ context: ModelContext) throws {
        let now = Date.now
        context.insert(CharacterRecord(character: EverlyCharacter(
            id: "character", name: "Sample", avatarPath: nil, status: "", persona: "", scenario: "",
            firstMessage: "", exampleDialogue: "", systemPrompt: "", lorebookJSON: nil,
            alternateGreetings: [], extensionsJSON: nil, avatarStyle: "rose", isArchived: false,
            chatModelOverride: nil, ttsVoice: nil, proactiveMessagesEnabled: false,
            proactiveMinimumHours: 8, proactiveMaximumHours: 24, nextProactiveMessageAt: nil,
            momentsEnabled: false, momentMinimumHours: 8, momentMaximumHours: 24,
            nextMomentAt: nil, createdAt: now, updatedAt: now
        )))
        context.insert(ConversationRecord(conversation: EverlyConversation(
            id: scope.conversationID, title: "Sample", kind: .direct, participantIDs: ["character"],
            participantOrder: ["character"], groupReplyMode: .automatic, selectedResponderID: nil,
            generatesVoiceReplies: false, isPinned: false, lastReadAt: nil, createdAt: now, updatedAt: now
        )))
        context.insert(MessageRecord(message: EverlyMessage(
            id: scope.messageID, conversationID: scope.conversationID, senderID: "user", senderName: "User",
            role: .user, text: "", status: .sent, errorCode: nil, attachmentIDs: [scope.attachmentID],
            replacesMessageID: nil, createdAt: now, updatedAt: now
        )))
        context.insert(AttachmentRecord(attachment: EverlyAttachment(
            id: scope.attachmentID, messageID: scope.messageID, momentID: nil, kind: .file,
            relativePath: "files/sample.pdf", thumbnailRelativePath: nil, mimeType: "application/pdf",
            transcript: nil, byteCount: 10, createdAt: now
        )))
        context.insert(DocumentAttachmentRecord(DocumentAttachmentMetadata(
            attachmentID: scope.attachmentID, originalFilename: "sample.pdf", format: .pdf, importedAt: now
        )))
        try context.save()
    }

    private func extraction(_ chunks: [DocumentTextChunk], pending: [Int] = []) -> DocumentExtraction {
        DocumentExtraction(
            attachmentID: scope.attachmentID, version: DocumentExtractionLimits.version, format: .pdf,
            encoding: "UTF-8", chunks: chunks, sourceUnitCount: 200, pendingOCRPages: pending
        )
    }

    private func snapshot(_ extraction: DocumentExtraction, index: Data? = nil) -> DocumentIndexSnapshot {
        DocumentIndexSnapshot(
            scope: scope, extraction: extraction, sourceUpdatedAt: .now, sourcePayload: Data(),
            indexRevision: nil, indexPayload: index
        )
    }

    private struct Embedding: DocumentEmbeddingProviding {
        let revision: Int?
        var dimension = 2
        func model(for documentSample: String) -> (any DocumentEmbeddingModel)? {
            revision.map { Model(revision: $0, dimension: dimension) }
        }
    }

    private struct Model: DocumentEmbeddingModel {
        let revision: Int
        let dimension: Int
        var signature: DocumentEmbeddingSignature {
            DocumentEmbeddingSignature(model: "fixture", language: "en", revision: revision, dimension: dimension)
        }
        func acceptsQuery(_ text: String) -> Bool { true }
        func vector(for text: String) -> [Float]? {
            let related = text.contains("savings") || text.contains("vault")
            let coordinates: [Float] = related ? [1, 0] : [0, 1]
            return coordinates + Array(repeating: 0, count: dimension - 2)
        }
    }
}
