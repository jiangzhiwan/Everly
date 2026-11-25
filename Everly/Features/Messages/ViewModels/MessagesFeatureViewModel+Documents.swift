import Foundation
import UniformTypeIdentifiers

/// User-facing copy for import failures; kept outside the parser so the parsing
/// components stay independent of localization and storage.
extension DocumentImportError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .unreadable:
            AppLocalization.string("无法读取这个文件，请重新选择。")
        case .tooLarge:
            AppLocalization.string("文件超过 25 MB，无法发送。")
        case .unsupportedFormat:
            AppLocalization.string("暂不支持这种文件格式，可发送文本、代码、JSON、CSV 或 PDF。")
        case .empty:
            AppLocalization.string("文件是空的，没有可理解的内容。")
        case .parsingFailed:
            AppLocalization.string("文件无法解析，可能已损坏或编码不受支持。")
        case .cancelled:
            AppLocalization.string("文件处理已取消。")
        }
    }
}

extension MessagesFeatureViewModel {
    /// Prepares one security-scoped file for the pending tray; nothing touches the media store yet.
    func prepareDocument(at url: URL) async throws -> PendingChatDocument {
        try await documentImportService.prepareDocument(at: url)
    }

    var supportedDocumentTypes: [UTType] {
        documentImportService.supportedTypes()
    }

    /// Stores the original, commits the message atomically, then parses into derived extraction.
    /// Storage or commit failures roll the stored file back; parse failures never lose the message.
    func sendDocumentMessage(
        _ text: String,
        documents: [PendingChatDocument],
        conversationID: String,
        user: PersonSummary
    ) async throws {
        try Task.checkCancellation()
        guard !documents.isEmpty else { return }
        try requireConversationWriteAccess(conversationID)
        onInteractiveWorkStart?()
        cancelConversationTasks(conversationID: conversationID)
        let id = UUID()
        let task = Task {
            try await performDocumentSend(
                text, documents: documents, conversationID: conversationID, user: user, taskID: id
            )
        }
        documentTasks[conversationID] = DocumentTask(id: id, attachmentID: nil, task: task)
        defer { finishDocumentTask(conversationID: conversationID, id: id) }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performDocumentSend(
        _ text: String,
        documents: [PendingChatDocument],
        conversationID: String,
        user: PersonSummary,
        taskID: UUID
    ) async throws {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard documents.count <= DocumentAttachmentLimits.maximumPerMessage else {
            throw EverlyError.invalidInput(AppLocalization.string("每条消息最多发送 4 个文件。"))
        }
        guard let conversation = try conversationRepository.conversation(id: conversationID) else {
            throw EverlyError.itemNotFound
        }

        try prepareHistory(conversationID: conversationID)
        generationErrors[conversationID] = nil
        voiceErrors[conversationID] = nil

        let messageID = UUID().uuidString
        let now = Date.now
        let attachmentIDs = documents.map { _ in UUID().uuidString }

        var storedPaths: [String] = []
        var attachments: [EverlyAttachment] = []
        var metadataList: [DocumentAttachmentMetadata] = []
        do {
            for (offset, document) in documents.enumerated() {
                try Task.checkCancellation()
                let stored = try await mediaStore.save(
                    document.data, kind: .file, fileExtension: Self.fileExtension(for: document.format)
                )
                storedPaths.append(stored.relativePath)
                let thumbnailPath = try? await storeDocumentThumbnail(document)
                if let thumbnailPath {
                    storedPaths.append(thumbnailPath)
                }
                let metadata = DocumentAttachmentMetadata(
                    attachmentID: attachmentIDs[offset],
                    originalFilename: document.originalFilename,
                    format: document.format,
                    importedAt: now
                )
                metadataList.append(metadata)
                attachments.append(EverlyAttachment(
                    id: metadata.id,
                    messageID: messageID,
                    momentID: nil,
                    kind: .file,
                    relativePath: stored.relativePath,
                    thumbnailRelativePath: thumbnailPath,
                    mimeType: Self.mimeType(for: document.format),
                    transcript: nil,
                    byteCount: stored.byteCount,
                    createdAt: now
                ))
            }
        } catch {
            try? await removeStoredFiles(storedPaths)
            throw error
        }

        let message = EverlyMessage(
            id: messageID,
            conversationID: conversationID,
            senderID: user.id,
            senderName: user.name,
            role: .user,
            text: trimmedText,
            status: .sent,
            errorCode: nil,
            attachmentIDs: attachmentIDs,
            replacesMessageID: nil,
            createdAt: now,
            updatedAt: now
        )

        do {
            try Task.checkCancellation()
            try validateGroupAudience(conversation)
            let updatedConversation = try documentAttachmentRepository.save(
                message: message,
                attachments: attachments,
                documents: metadataList,
                marksRead: true
            )
            conversationRecords[updatedConversation.id] = updatedConversation
            cache(message)
        } catch {
            try? await removeStoredFiles(storedPaths)
            throw error
        }

        // Parsing happens after the message commits: failures surface on the card
        // without losing the user's sent message or the stored original.
        for (offset, document) in documents.enumerated() {
            let attachmentID = attachmentIDs[offset]
            do {
                try Task.checkCancellation()
                updateParsingDocument(attachmentID, conversationID: conversationID, taskID: taskID)
                let extraction: DocumentExtraction
                do {
                    defer { updateParsingDocument(nil, conversationID: conversationID, taskID: taskID) }
                    extraction = try await documentImportService.parse(
                        document, attachmentID: attachmentID, startingOCRAt: 1,
                        reportProgress: progressReporter(attachmentID: attachmentID, conversationID: conversationID, taskID: taskID)
                    )
                }
                try Task.checkCancellation()
                try documentAttachmentRepository.save(extraction: extraction)
                refreshDocumentPresentation(conversationID: conversationID)
                try await prepareDocumentIndex(scope: DocumentIndexScope(
                    attachmentID: extraction.attachmentID, messageID: messageID, conversationID: conversationID
                ))
            } catch is CancellationError {
                return
            } catch DocumentImportError.cancelled {
                return
            } catch {
                logger.error("Document parse failed after the message committed.")
            }
        }

        if !Task.isCancelled {
            try startResponseGeneration(conversationID: conversationID, replacingMessageID: nil)
        }
    }

    /// Loads the persisted extraction for one attachment, or nil when it never completed.
    func documentExtraction(attachmentID: String) throws -> DocumentExtraction? {
        try documentAttachmentRepository.extraction(attachmentID: attachmentID)
    }

    func documentMetadata(attachmentID: String) throws -> DocumentAttachmentMetadata? {
        try documentAttachmentRepository.document(attachmentID: attachmentID)
    }

    private func removeStoredFiles(_ paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        let transaction = try await mediaStore.stageDeletion(relativePaths: paths)
        try? await mediaStore.commitDeletion(transaction)
    }

    /// Renders and stores the PDF first-page preview. The thumbnail is derived
    /// data: failures degrade to `nil` (icon-only card) and never fail the send,
    /// while storage failures are recorded before the original continues.
    private func storeDocumentThumbnail(_ document: PendingChatDocument) async throws -> String? {
        let generator = DocumentThumbnailGenerator()
        guard let thumbnailData = try await generator.thumbnailData(
            for: document.data, format: document.format
        ) else {
            return nil
        }
        do {
            let stored = try await mediaStore.save(thumbnailData, kind: .file, fileExtension: "jpg")
            return stored.relativePath
        } catch {
            logger.error("Document thumbnail storage failed; the card keeps the icon-only presentation.")
            return nil
        }
    }

    /// Loads the stored preview for one file attachment, or nil when absent.
    func documentThumbnailData(attachmentID: String) async -> Data? {
        guard let attachment = try? attachmentRepository.attachment(id: attachmentID),
              let thumbnailPath = attachment.thumbnailRelativePath else {
            return nil
        }
        return try? await mediaStore.data(for: thumbnailPath)
    }

    /// Resolves the validated in-store URL of one stored document for previews.
    func documentFileURL(attachmentID: String) async -> URL? {
        guard let attachment = try? attachmentRepository.attachment(id: attachmentID),
              attachment.kind == .file else {
            return nil
        }
        return try? await mediaStore.fileURL(for: attachment.relativePath)
    }

    /// Resumes the PDF OCR window for one stored attachment; previously
    /// recognized pages are kept and unread pages stay explicitly pending.
    func continueDocumentOCR(attachmentID: String, conversationID: String) {
        guard let attachment = try? attachmentRepository.attachment(id: attachmentID),
              attachment.kind == .file,
              let metadata = try? documentAttachmentRepository.document(attachmentID: attachmentID),
              metadata.format == .pdf else {
            return
        }
        let pendingPages = (try? documentAttachmentRepository.extraction(attachmentID: attachmentID))?
            .flatMap(\.pendingOCRPages) ?? []
        guard let firstPending = pendingPages.min() else { return }
        startDocumentReprocessing(attachment, metadata: metadata, conversationID: conversationID, startingOCRAt: firstPending)
    }

    /// Re-parses a stored document from scratch after a failed parse.
    func retryDocumentParse(attachmentID: String, conversationID: String) {
        guard let attachment = try? attachmentRepository.attachment(id: attachmentID),
              attachment.kind == .file,
              let metadata = try? documentAttachmentRepository.document(attachmentID: attachmentID) else {
            return
        }
        startDocumentReprocessing(attachment, metadata: metadata, conversationID: conversationID, startingOCRAt: 1)
    }

    func isHandlingDocument(conversationID: String) -> Bool {
        documentTasks[conversationID] != nil
    }

    private func updateParsingDocument(_ attachmentID: String?, conversationID: String, taskID: UUID) {
        guard documentTasks[conversationID]?.id == taskID else { return }
        documentTasks[conversationID]?.attachmentID = attachmentID
        documentTasks[conversationID]?.progress = .parsing
    }

    private func progressReporter(
        attachmentID: String, conversationID: String, taskID: UUID
    ) -> DocumentProgressReporter {
        { [weak self] progress in
            await self?.recordDocumentProgress(
                progress, attachmentID: attachmentID, conversationID: conversationID, taskID: taskID
            )
        }
    }

    private func recordDocumentProgress(
        _ progress: DocumentProcessingProgress, attachmentID: String, conversationID: String, taskID: UUID
    ) {
        guard !Task.isCancelled, let operation = documentTasks[conversationID],
              operation.id == taskID, operation.attachmentID == attachmentID else { return }
        documentTasks[conversationID]?.progress = progress
    }

    func cancelDocumentTask(conversationID: String) {
        documentTasks.removeValue(forKey: conversationID)?.task.cancel()
    }

    private func finishDocumentTask(conversationID: String, id: UUID) {
        guard documentTasks[conversationID]?.id == id else { return }
        documentTasks[conversationID] = nil
    }

    private func startDocumentReprocessing(
        _ attachment: EverlyAttachment,
        metadata: DocumentAttachmentMetadata,
        conversationID: String,
        startingOCRAt firstOCRPage: Int
    ) {
        guard documentTasks[conversationID] == nil,
              let messageID = attachment.messageID,
              let message = storedMessage(id: messageID, conversationID: conversationID),
              message.role == .user, message.attachmentIDs.contains(attachment.id) else { return }
        let scope = DocumentIndexScope(
            attachmentID: attachment.id, messageID: messageID, conversationID: conversationID
        )
        let id = UUID()
        let task = Task<Void, Error> {
            defer { finishDocumentTask(conversationID: conversationID, id: id) }
            await reprocessDocument(attachment, metadata: metadata, scope: scope, startingOCRAt: firstOCRPage, taskID: id)
        }
        documentTasks[conversationID] = DocumentTask(id: id, attachmentID: attachment.id, task: task)
    }

    private func reprocessDocument(
        _ attachment: EverlyAttachment,
        metadata: DocumentAttachmentMetadata,
        scope: DocumentIndexScope,
        startingOCRAt firstOCRPage: Int,
        taskID: UUID
    ) async {
        do {
            try Task.checkCancellation()
            let data = try await mediaStore.data(for: attachment.relativePath)
            try Task.checkCancellation()
            let document = PendingChatDocument(
                id: attachment.id,
                originalFilename: metadata.originalFilename,
                format: metadata.format,
                data: data
            )
            let fresh = try await documentImportService.parse(
                document, attachmentID: attachment.id, startingOCRAt: firstOCRPage,
                reportProgress: progressReporter(
                    attachmentID: attachment.id, conversationID: scope.conversationID, taskID: taskID
                )
            )
            try Task.checkCancellation()
            guard documentTasks[scope.conversationID]?.id == taskID,
                  try attachmentRepository.attachment(id: attachment.id) == attachment else { return }
            let previous = try? documentAttachmentRepository.extraction(attachmentID: attachment.id)
            let merged = try previous?.mergingContinuation(fresh, startingOCRAt: firstOCRPage) ?? fresh
            try documentAttachmentRepository.save(extraction: merged)
            refreshDocumentPresentation(conversationID: scope.conversationID)
            try await prepareDocumentIndex(scope: scope)
        } catch is CancellationError {
            return
        } catch DocumentImportError.cancelled {
            return
        } catch {
            logger.error("Document re-parse failed; the card keeps its honest unread state.")
        }
    }

    private func prepareDocumentIndex(scope: DocumentIndexScope) async throws {
        do {
            guard let snapshot = try documentAttachmentRepository.indexSnapshot(scope: scope) else { return }
            let result = try await documentExcerptSelector.indexAndSelect(snapshot: snapshot, question: nil, limit: 0)
            try Task.checkCancellation()
            try saveDocumentIndex(result.updatedIndex, for: snapshot)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            logger.error("Document index could not be saved. Extractions remain available for lexical selection.")
        }
    }

    private func saveDocumentIndex(_ payload: Data?, for snapshot: DocumentIndexSnapshot) throws {
        guard let payload else { return }
        try documentAttachmentRepository.saveIndex(payload, for: snapshot)
    }

    /// Presentation caches hold parse state; recompute so card states reflect
    /// newly saved extractions without waiting for a history reload.
    private func refreshDocumentPresentation(conversationID: String) {
        guard let records = messageRecords[conversationID] else { return }
        messagesByConversation[conversationID] = presentationMessages(records)
    }

    static func fileExtension(for format: DocumentFormat) -> String {
        switch format {
        case .plainText: "txt"
        case .markdown: "md"
        case .json: "json"
        case .sourceText: "swift"
        case .pdf: "pdf"
        case .docx: "docx"
        case .csv: "csv"
        case .xlsx: "xlsx"
        case .pptx: "pptx"
        }
    }

    static func mimeType(for format: DocumentFormat) -> String {
        switch format {
        case .plainText: "text/plain"
        case .markdown: "text/markdown"
        case .json: "application/json"
        case .sourceText: "text/plain"
        case .pdf: "application/pdf"
        case .docx: "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case .csv: "text/csv"
        case .xlsx: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case .pptx: "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        }
    }

    struct PreparedDocumentChatContext {
        struct Source {
            let scope: DocumentIndexScope
            let metadata: DocumentAttachmentMetadata
            let snapshot: DocumentIndexSnapshot?
        }

        let sources: [Source]
        let context: DocumentChatContext
    }

    /// Builds one shared context for the most recent authorized attachment batch.
    func documentChatContext(
        conversationID: String, messages: [EverlyMessage]
    ) async throws -> PreparedDocumentChatContext? {
        let userMessages = messages.filter {
            $0.conversationID == conversationID && $0.role == .user && $0.status == .sent
        }
        let question = userMessages.last?.text ?? ""
        for message in userMessages.reversed() {
            try Task.checkCancellation()
            var sources: [PreparedDocumentChatContext.Source] = []
            for attachmentID in message.attachmentIDs {
                guard sources.count < DocumentAttachmentLimits.maximumPerMessage else { break }
                let scope = DocumentIndexScope(attachmentID: attachmentID, messageID: message.id, conversationID: conversationID)
                if let metadata = try documentAttachmentRepository.authorizedDocument(scope: scope) {
                    sources.append(PreparedDocumentChatContext.Source(
                        scope: scope, metadata: metadata,
                        snapshot: try documentAttachmentRepository.indexSnapshot(scope: scope)
                    ))
                }
            }
            guard !sources.isEmpty else { continue }
            var documents: [DocumentChatContext.Source] = []
            for source in sources {
                let filename = source.metadata.originalFilename
                let chunks: [DocumentTextChunk]
                if let snapshot = source.snapshot {
                    chunks = try await selectDocumentExcerpts(snapshot: snapshot, question: question)
                } else {
                    chunks = []
                }
                documents.append(DocumentChatContext.Source(
                    filename: filename,
                    sections: chunks.map { chunk in
                        DocumentChatContext.Section(
                            filename: filename, sourceLocation: Self.sourceLocationDescription(chunk.position), text: chunk.text
                        )
                    },
                    pendingOCRPages: source.snapshot?.extraction.pendingOCRPages ?? [],
                    isExtractionAvailable: source.snapshot != nil
                ))
            }
            let prepared = PreparedDocumentChatContext(sources: sources, context: DocumentChatContext(sources: documents))
            try validateDocumentChatContext(prepared)
            return prepared
        }
        return nil
    }

    /// Revalidates every source immediately before dispatch, after any other awaits.
    func validateDocumentChatContext(_ context: PreparedDocumentChatContext?) throws {
        try Task.checkCancellation()
        guard let context else { return }
        for source in context.sources {
            guard try documentAttachmentRepository.authorizedDocument(scope: source.scope) == source.metadata else {
                throw CancellationError()
            }
            if let snapshot = source.snapshot {
                guard try documentAttachmentRepository.isCurrentIndexSource(snapshot) else { throw CancellationError() }
            } else if try documentAttachmentRepository.indexSnapshot(scope: source.scope) != nil {
                throw CancellationError()
            }
        }
    }

    private func selectDocumentExcerpts(snapshot: DocumentIndexSnapshot, question: String) async throws -> [DocumentTextChunk] {
        let limit = DocumentChatContext.maximumSections
        let result: DocumentExcerptSelector.Result
        do {
            result = try await documentExcerptSelector.indexAndSelect(snapshot: snapshot, question: question, limit: limit)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            logger.error("Document index could not be prepared. Falling back to lexical selection.")
            return try await documentExcerptSelector.select(chunks: snapshot.extraction.chunks, question: question, limit: limit)
        }
        try Task.checkCancellation()
        do {
            try saveDocumentIndex(result.updatedIndex, for: snapshot)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            logger.error("Document index checkpoint could not be saved.")
        }
        return result.chunks
    }

    /// Source positions stay stable and human-readable for model citations.
    static func sourceLocationDescription(_ position: DocumentSourcePosition) -> String {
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
        case .docxParagraph(let start, let end):
            start == end ? "paragraph \(start)" : "paragraphs \(start)-\(end)"
        case .docxTable(let row):
            "table row \(row)"
        case .xlsx(let sheet, let sheetName, let row):
            sheetName.isEmpty ? "sheet \(sheet) row \(row)" : "sheet \(sheet) row \(row) (\(sheetName))"
        case .pptxSlide(let slide):
            "slide \(slide)"
        }
    }
}
