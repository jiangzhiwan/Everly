import Foundation
import SwiftData

@main
@MainActor
struct DocumentChatCheck {
    private enum Failure: Error { case assertion(String) }

    private static let timestamp = Date(timeIntervalSinceReferenceDate: 900_000)

    static func main() async throws {
        try await verifyImportValidation()
        try await verifyPersistenceAndDeletion()
        try verifyPromptContext()
        try await verifyExcerptSelection()
        print("Document chat checks passed for import, persistence, deletion, excerpt selection, and prompt bounds.")
    }

    private static func verifyExcerptSelection() async throws {
        let selector = DocumentExcerptSelector()
        let chunks = (0..<12).map { ordinal in
            DocumentTextChunk(
                ordinal: ordinal,
                position: .pdf(page: ordinal + 1, method: .textLayer),
                text: ordinal == 11 ? "The project codename is Snapdragon." : "The project status is unchanged."
            )
        }
        let matches = try await selector.select(chunks: chunks, question: "Where is the project codename?", limit: 8)
        try expect(matches.count == 8, "Excerpt results exceeded the limit")
        try expect(matches.first?.position == .pdf(page: 12, method: .textLayer), "A relevant late page was missed")

        let overview = try await selector.select(chunks: chunks, question: "", limit: 8)
        try expect(overview.map(\.ordinal) == Array(0..<8), "An empty question changed overview order")

        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await selector.select(chunks: chunks, question: "codename", limit: 8)
        }
        do {
            _ = try await cancelled.value
            throw Failure.assertion("Cancelled excerpt selection returned usable data")
        } catch is CancellationError {
            // A cancelled selection must not reach the prompt builder.
        }

        let gapOnly = DocumentChatContext(filename: "scan.pdf", sections: [], pendingOCRPages: [1, 2])
        try expect(gapOnly.promptText.contains("unknown in scan.pdf: 1, 2"), "An extraction with no readable excerpts hid OCR gaps")
        let unread = DocumentChatContext(filename: "notes.txt", sections: [], pendingOCRPages: [], isExtractionAvailable: false)
        try expect(unread.promptText.contains("No text has been extracted"), "Unread status was lost")
    }

    // MARK: - Import validation

    private static func verifyImportValidation() async throws {
        let service = DocumentImportService()

        let textURL = try makeTemporaryFile(name: "notes.txt", contents: "第一行\nSecond line")
        let text = try await service.prepareDocument(at: textURL)
        try expect(text.format == .plainText && text.data == Data("第一行\nSecond line".utf8), "Text import changed content")

        let jsonURL = try makeTemporaryFile(name: "data.json", contents: #"{"k": [1, 2]}"#)
        let json = try await service.prepareDocument(at: jsonURL)
        try expect(json.format == .json, "JSON intent was lost")

        let csvURL = try makeTemporaryFile(name: "表.csv", contents: "a,b\n1,2")
        let csv = try await service.prepareDocument(at: csvURL)
        try expect(csv.format == .csv, "CSV intent was lost")

        let markdownURL = try makeTemporaryFile(name: "README.md", contents: "# Title")
        let markdown = try await service.prepareDocument(at: markdownURL)
        try expect(markdown.format == .markdown, "Markdown mapped incorrectly")

        let codeURL = try makeTemporaryFile(name: "main.swift", contents: "print(1)")
        let code = try await service.prepareDocument(at: codeURL)
        try expect(code.format == .sourceText, "Source-code mapping changed")

        let pdfHeader = Data("%PDF-1.7 fake".utf8)
        let pdfURL = try makeTemporaryFile(name: "doc.pdf", contents: pdfHeader)
        let pdfDocument = try await service.prepareDocument(at: pdfURL)
        try expect(pdfDocument.format == .pdf && pdfDocument.data == pdfHeader, "PDF import lost bytes")

        // Since 2026-11-21 Office OOXML is supported; declared Office extensions
        // must still validate against the archive structure, legacy binaries stay out.
        try await rejects(service, url: try makeTemporaryFile(name: "report.docx", contents: Data("PK\u{3}\u{4}docx".utf8)),
                          error: .unsupportedFormat, reason: "DOCX content did not validate as OOXML")
        try await rejects(service, url: try makeTemporaryFile(name: "book.xlsx", contents: Data("PK\u{3}\u{4}xlsx".utf8)),
                          error: .unsupportedFormat, reason: "XLSX content did not validate as OOXML")
        try await rejects(service, url: try makeTemporaryFile(name: "deck.pptx", contents: Data("PK\u{3}\u{4}pptx".utf8)),
                          error: .unsupportedFormat, reason: "PPTX content did not validate as OOXML")
        try await rejects(service, url: try makeTemporaryFile(name: "notes.doc", contents: Data("PK\u{3}\u{4}doc".utf8)),
                          error: .unsupportedFormat, reason: "Legacy binary Office accepted")
        try await rejects(service, url: try makeTemporaryFile(name: "archive.zip", contents: Data("PK\u{3}\u{4}zip".utf8)),
                          error: .unsupportedFormat, reason: "Unsupported extension accepted")
        try await rejects(service, url: try makeTemporaryFile(name: "fake.pdf", contents: Data("plain text".utf8)),
                          error: .unsupportedFormat, reason: "Content signature ignored")
        try await rejects(service, url: try makeTemporaryFile(name: "empty.txt", contents: Data()),
                          error: .empty, reason: "Empty file accepted")
        try await rejects(service,
                          url: try makeTemporaryFile(name: "big.txt", contents: Data(repeating: 65, count: DocumentAttachmentLimits.maximumBytes + 1)),
                          error: .tooLarge, reason: "Size cap ignored")

        // A fake PDF fails at parse time with the honest error, never a partial success.
        do {
            _ = try await service.parse(pdfDocument, attachmentID: "parse-fake")
            throw Failure.assertion("Fake PDF parsed")
        } catch DocumentImportError.parsingFailed {}
        let parsedText = try await service.parse(text, attachmentID: "parse-text")
        try expect(parsedText.chunks.first?.position == .lines(start: 1, end: 2), "Parse lost source lines")
    }

    // MARK: - Persistence, reopen and deletion

    private static func verifyPersistenceAndDeletion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let location = EverlyStorageLocation(applicationSupportURL: root)
        let media = try LocalMediaStore(applicationSupportURL: location.directory)

        let container = try EverlyModelContainerFactory.make(storage: location)
        let context = container.mainContext
        let repository = SwiftDataChatMediaMessageRepository(context: context)
        let deletion = SwiftDataChatContentDeletionRepository(context: context)

        context.insert(ConversationRecord(conversation: EverlyConversation(
            id: "chat", title: "Doc", kind: .direct, participantIDs: ["character"],
            participantOrder: ["character"], groupReplyMode: .automatic, selectedResponderID: nil,
            generatesVoiceReplies: false, isPinned: false, lastReadAt: nil, createdAt: timestamp, updatedAt: timestamp
        )))

        let stored = try await media.save(Data("文件正文".utf8), kind: .file, fileExtension: "txt")
        let metadata = DocumentAttachmentMetadata(
            attachmentID: "doc-1", originalFilename: "notes.txt", format: .plainText, importedAt: timestamp
        )
        let attachment = EverlyAttachment(
            id: "doc-1", messageID: "msg-1", momentID: nil, kind: .file,
            relativePath: stored.relativePath, thumbnailRelativePath: nil,
            mimeType: "text/plain", transcript: nil, byteCount: stored.byteCount, createdAt: timestamp
        )
        let message = EverlyMessage(
            id: "msg-1", conversationID: "chat", senderID: "user", senderName: "U",
            role: .user, text: "看下这个文件", status: .sent, errorCode: nil,
            attachmentIDs: ["doc-1"], replacesMessageID: nil, createdAt: timestamp, updatedAt: timestamp
        )
        _ = try repository.save(message: message, attachments: [attachment], documents: [metadata], marksRead: true)

        let extraction = DocumentExtraction(
            attachmentID: "doc-1", version: DocumentExtractionLimits.version, format: .plainText,
            encoding: "UTF-8", chunks: [DocumentTextChunk(ordinal: 0, position: .lines(start: 1, end: 1), text: "文件正文")],
            sourceUnitCount: 1
        )
        try repository.save(extraction: extraction)
        try expect(try repository.extraction(attachmentID: "doc-1") == extraction, "Extraction did not survive save")

        // Replacing a stale version must not duplicate rows.
        var updated = extraction
        updated = DocumentExtraction(
            attachmentID: "doc-1", version: DocumentExtractionLimits.version, format: .plainText,
            encoding: "UTF-8", chunks: [
                DocumentTextChunk(ordinal: 0, position: .lines(start: 1, end: 1), text: "文件正文"),
                DocumentTextChunk(ordinal: 1, position: .lines(start: 2, end: 2), text: "补充")
            ],
            sourceUnitCount: 2
        )
        try repository.save(extraction: updated)
        try expect(try repository.extraction(attachmentID: "doc-1") == updated, "Extraction replacement failed")

        try rejects { try repository.save(extraction: DocumentExtraction(
            attachmentID: "missing", version: DocumentExtractionLimits.version, format: .plainText,
            encoding: "UTF-8", chunks: [], sourceUnitCount: 0
        )) }

        // A damaged payload reads as nil instead of fabricating content.
        let record = try DocumentExtractionRecord.find(id: "doc-1", in: context)
        record?.extractionJSON = Data("broken".utf8)
        try expect(try repository.extraction(attachmentID: "doc-1") == nil, "Damaged extraction became content")

        // Message deletion removes the derived extraction with the attachment.
        let plan = try deletion.makePlan(scope: .message(conversationID: "chat", messageID: "msg-1"))
        try expect(plan.mediaRelativePaths == [stored.relativePath], "Deletion plan missed the original file")
        try deletion.apply(plan, updating: nil)
        try expect(try repository.extraction(attachmentID: "doc-1") == nil, "Extraction survived message deletion")
        try expect(try repository.document(attachmentID: "doc-1") == nil, "Metadata survived message deletion")
        try expect(try context.fetchCount(FetchDescriptor<DocumentExtractionRecord>()) == 0, "Extraction row leaked")
    }

    // MARK: - Prompt context bounds

    private static func verifyPromptContext() throws {
        let character = EverlyCharacter(
            id: "c", name: "角色", avatarPath: nil, status: "", persona: "", scenario: "",
            firstMessage: "", exampleDialogue: "", systemPrompt: "", lorebookJSON: nil,
            alternateGreetings: [], extensionsJSON: nil, avatarStyle: "rose", isArchived: false,
            chatModelOverride: nil, ttsVoice: nil, proactiveMessagesEnabled: false,
            proactiveMinimumHours: 8, proactiveMaximumHours: 24, nextProactiveMessageAt: nil,
            momentsEnabled: false, momentMinimumHours: 8, momentMaximumHours: 24,
            nextMomentAt: nil, createdAt: timestamp, updatedAt: timestamp
        )
        let longText = String(repeating: "字", count: 900)
        var chunks: [DocumentTextChunk] = []
        for ordinal in 0..<12 {
            chunks.append(DocumentTextChunk(
                ordinal: ordinal, position: .lines(start: ordinal * 10 + 1, end: ordinal * 10 + 9), text: longText
            ))
        }
        let extraction = DocumentExtraction(
            attachmentID: "doc-1", version: DocumentExtractionLimits.version, format: .plainText,
            encoding: "UTF-8", chunks: chunks, sourceUnitCount: 120
        )
        let context = DirectChatContext(
            character: character,
            conversationMessages: [EverlyMessage(
                id: "m", conversationID: "chat", senderID: "u", senderName: "U", role: .user,
                text: "总结", status: .sent, errorCode: nil, attachmentIDs: ["doc-1"],
                replacesMessageID: nil, createdAt: timestamp, updatedAt: timestamp
            )],
            digests: [], memories: [], userProfile: .empty, lifeDataSummary: nil,
            documentContext: DocumentChatContext(
                filename: "notes.txt",
                sections: extraction.chunks.prefix(8).map { chunk in
                    guard case .lines(let start, _) = chunk.position else {
                        return DocumentChatContext.Section(filename: "notes.txt", sourceLocation: "unknown", text: chunk.text)
                    }
                    return DocumentChatContext.Section(filename: "notes.txt", sourceLocation: "lines \(start)", text: chunk.text)
                },
                pendingOCRPages: [3, 4]
            )
        )
        let prompt = DirectChatPromptBuilder().messages(context: context)
        let system = prompt.first?.content ?? ""
        let sectionsInPrompt = system.components(separatedBy: "[notes.txt · lines").count - 1
        try expect(sectionsInPrompt == 8, "Document section bound changed: \(sectionsInPrompt)")
        try expect(system.contains("pendingOCR") == false && system.contains("3, 4"), "OCR gaps were not stated")
        try expect(system.contains("reference data"), "Document text lacked the reference-data framing")
        let totalDocumentCharacters = system.components(separatedBy: "[notes.txt · lines").dropFirst()
            .reduce(0) { $0 + $1.count }
        try expect(totalDocumentCharacters < 12_000 + 12 * 40, "Document text exceeded its budget")

        // Group prompts follow the same bounds.
        let groupContext = GroupChatContext(
            conversationID: "group-document-check",
            character: character, participants: [character], conversationMessages: [],
            summary: nil, userProfile: .empty, lifeDataSummary: nil,
            documentContext: context.documentContext
        )
        let groupPrompt = GroupChatPromptBuilder().messages(context: groupContext)
        let groupSystem = groupPrompt.first?.content ?? ""
        try expect(groupSystem.components(separatedBy: "[notes.txt · lines").count - 1 == 8, "Group document bound changed")
        try expect(groupSystem.contains("3, 4"), "Group OCR gaps were not stated")

        // PDF source positions render with their method.
        try expect(DocumentChatCheck.location(.pdf(page: 2, method: .ocr)).contains("OCR"), "PDF OCR location lost its method")
        try expect(DocumentChatCheck.location(.pdf(page: 2, method: .textLayer)) == "page 2", "PDF text location changed")
        try expect(DocumentChatCheck.location(.csv(row: 3, startColumn: 1, endColumn: 4)) == "row 3 columns 1-4", "CSV location changed")
    }

    private static func location(_ position: DocumentSourcePosition) -> String {
        switch position {
        case .lines(let start, let end):
            start == end ? "line \(start)" : "lines \(start)-\(end)"
        case .csv(let row, let startColumn, let endColumn):
            startColumn == endColumn ? "row \(row) column \(startColumn)" : "row \(row) columns \(startColumn)-\(endColumn)"
        case .pdf(let page, let method):
            switch method {
            case .textLayer: "page \(page)"
            case .ocr: "page \(page) (OCR)"
            }
        }
    }

    // MARK: - Helpers

    private static func makeTemporaryFile(name: String, contents: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("everly-doc-check-\(UUID().uuidString)-\(name)")
        try contents.write(to: url)
        return url
    }

    private static func makeTemporaryFile(name: String, contents: String) throws -> URL {
        try makeTemporaryFile(name: name, contents: Data(contents.utf8))
    }

    private static func rejects(
        _ service: DocumentImportService, url: URL, error: DocumentImportError, reason: String
    ) async throws {
        do {
            _ = try await service.prepareDocument(at: url)
            throw Failure.assertion(reason)
        } catch let caught as DocumentImportError {
            try expect(caught == error, "\(reason): got \(caught)")
        }
    }

    private static func rejects(_ operation: () throws -> Void) throws {
        do {
            try operation()
            throw Failure.assertion("Expected extraction rejection")
        } catch EverlyError.persistenceFailed {}
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        guard condition else { throw Failure.assertion(reason) }
    }
}
