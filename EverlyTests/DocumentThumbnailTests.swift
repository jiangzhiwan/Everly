import Foundation
import PDFKit
import UIKit
import XCTest
@testable import Everly

@MainActor
final class DocumentThumbnailTests: XCTestCase {
    // MARK: - Generator

    func testPDFThumbnailRendersBoundedJPEG() async throws {
        let generator = DocumentThumbnailGenerator()
        let pdfData = try Self.makeSinglePagePDF()
        let thumbnailData = try await generator.thumbnailData(for: pdfData, format: .pdf)

        let jpeg = try XCTUnwrap(thumbnailData)
        let image = try XCTUnwrap(UIImage(data: jpeg))
        XCTAssertGreaterThan(image.size.width, 1)
        XCTAssertLessThanOrEqual(max(image.size.width, image.size.height), DocumentThumbnailGenerator.maximumPixelEdge + 1)
    }

    func testNonPDFAndCorruptDataReturnNil() async throws {
        let generator = DocumentThumbnailGenerator()
        let textData = Data("普通文本文档，没有预览图。".utf8)
        let textPreview = try await generator.thumbnailData(for: textData, format: .plainText)
        let csvPreview = try await generator.thumbnailData(for: textData, format: .csv)
        let corruptPreview = try await generator.thumbnailData(
            for: Data("%PDF-1.4 broken".utf8), format: .pdf
        )
        XCTAssertNil(textPreview)
        XCTAssertNil(csvPreview)
        XCTAssertNil(corruptPreview)
    }

    // MARK: - Persistence and deletion protection

    func testDocumentThumbnailPathRoundTripsAndIsDeletedWithLastReference() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let dependencies = fixture.dependencies

        let conversation = EverlyConversation(
            id: "conversation-doc-thumb",
            title: "文档会话",
            kind: .direct,
            participantIDs: ["character-1"],
            participantOrder: ["character-1"],
            groupReplyMode: .automatic,
            selectedResponderID: nil,
            generatesVoiceReplies: false,
            isPinned: false,
            lastReadAt: now,
            createdAt: now,
            updatedAt: now
        )
        try dependencies.conversationRepository.save(conversation)

        let message = EverlyMessage(
            id: "message-doc-thumb",
            conversationID: conversation.id,
            senderID: EverlyUserProfile.currentUserID,
            senderName: "我",
            role: .user,
            text: "请阅读这份资料",
            status: .sent,
            errorCode: nil,
            attachmentIDs: ["attachment-doc"],
            replacesMessageID: nil,
            createdAt: now,
            updatedAt: now
        )
        let attachment = EverlyAttachment(
            id: "attachment-doc",
            messageID: message.id,
            momentID: nil,
            kind: .file,
            relativePath: "Files/\(UUID().uuidString).pdf",
            thumbnailRelativePath: "Files/\(UUID().uuidString).jpg",
            mimeType: "application/pdf",
            transcript: nil,
            byteCount: 4_096,
            createdAt: now
        )
        let metadata = DocumentAttachmentMetadata(
            attachmentID: attachment.id,
            originalFilename: "项目资料.pdf",
            format: .pdf,
            importedAt: now
        )
        try dependencies.documentAttachmentRepository.save(
            message: message,
            attachments: [attachment],
            documents: [metadata],
            marksRead: true
        )

        // The stored preview path survives a reload.
        let stored = try dependencies.attachmentRepository.attachment(id: attachment.id)
        XCTAssertEqual(stored?.thumbnailRelativePath, attachment.thumbnailRelativePath)
        let referencedAfterSave = try dependencies.localDataRepository.referencedMediaPaths()
        XCTAssertTrue(referencedAfterSave.contains(attachment.thumbnailRelativePath!))

        // Deleting the only referencing message stages original and preview together.
        let plan = try dependencies.chatContentDeletionRepository.makePlan(
            scope: .message(conversationID: conversation.id, messageID: message.id)
        )
        XCTAssertEqual(plan.mediaRelativePaths, [attachment.relativePath, attachment.thumbnailRelativePath!])
        try dependencies.chatContentDeletionRepository.apply(plan, updating: nil)
        let referencedAfterDelete = try dependencies.localDataRepository.referencedMediaPaths()
        XCTAssertFalse(referencedAfterDelete.contains(attachment.thumbnailRelativePath!))
    }

    // MARK: - OCR continuation merge

    func testExtractionContinuationPreservesTextLayersAndPreviousOCR() throws {
        func chunk(_ ordinal: Int, page: Int, method: PDFTextMethod) -> DocumentTextChunk {
            DocumentTextChunk(ordinal: ordinal, position: .pdf(page: page, method: method), text: "page \(page) \(method)")
        }

        // First pass: text layer for pages 1-4 plus OCR for pages 1-2; pages 3-4 pending.
        let previous = DocumentExtraction(
            attachmentID: "attachment-doc",
            version: DocumentExtractionLimits.version,
            format: .pdf,
            encoding: "pdfkit",
            chunks: [
                chunk(0, page: 1, method: .textLayer), chunk(1, page: 2, method: .textLayer),
                chunk(2, page: 3, method: .textLayer), chunk(3, page: 4, method: .textLayer),
                chunk(4, page: 1, method: .ocr), chunk(5, page: 2, method: .ocr),
            ],
            sourceUnitCount: 4,
            pendingOCRPages: [3, 4]
        )

        // Continuation: fresh text layer for all pages plus OCR for pages 3-4.
        // The parser lists every page it did NOT OCR in this run as pending,
        // including pages already recognized in the earlier window.
        let next = DocumentExtraction(
            attachmentID: "attachment-doc",
            version: DocumentExtractionLimits.version,
            format: .pdf,
            encoding: "pdfkit",
            chunks: [
                chunk(0, page: 1, method: .textLayer), chunk(1, page: 2, method: .textLayer),
                chunk(2, page: 3, method: .textLayer), chunk(3, page: 4, method: .textLayer),
                chunk(4, page: 3, method: .ocr), chunk(5, page: 4, method: .ocr),
            ],
            sourceUnitCount: 4,
            pendingOCRPages: [1, 2]
        )

        let merged = try previous.mergingContinuation(next, startingOCRAt: 3)
        XCTAssertEqual(merged.pendingOCRPages, [], "Pages 1-2 were recognized earlier and 3-4 in this window; nothing may stay pending.")
        XCTAssertEqual(merged.chunks.count, 8, "Each page preserves the original text layer and its OCR result.")
        XCTAssertEqual(Set(merged.chunks.map(\.ordinal)), Set(merged.chunks.indices), "Ordinals stay dense for stable identities.")

        for page in 1...4 {
            let pageChunks = merged.chunks.filter {
                if case .pdf(let chunkPage, _) = $0.position, chunkPage == page { return true }
                return false
            }
            XCTAssertEqual(pageChunks.map(\.position), [
                .pdf(page: page, method: .textLayer), .pdf(page: page, method: .ocr)
            ])
        }
        XCTAssertEqual(
            merged.chunks.filter { if case .pdf(_, .ocr) = $0.position { return true }; return false }.count,
            4
        )
    }

    func testExtractionContinuationEnforcesCombinedTextBudget() {
        let earlier = DocumentExtraction(
            attachmentID: "pdf", version: 1, format: .pdf, encoding: "PDF",
            chunks: [.init(ordinal: 0, position: .pdf(page: 1, method: .ocr), text: "Previous OCR")],
            sourceUnitCount: 2, pendingOCRPages: [2]
        )
        let nearLimit = String(repeating: "x", count: DocumentExtractionLimits.maximumTextBytes)
        let later = DocumentExtraction(
            attachmentID: "pdf", version: 1, format: .pdf, encoding: "PDF",
            chunks: [.init(ordinal: 0, position: .pdf(page: 2, method: .ocr), text: nearLimit)],
            sourceUnitCount: 2, pendingOCRPages: [1]
        )
        XCTAssertThrowsError(try earlier.mergingContinuation(later, startingOCRAt: 2)) {
            XCTAssertEqual($0 as? DocumentParsingError, .textLimitExceeded)
        }
    }

    func testNonPDFContinuationTakesFreshResult() throws {
        let previous = DocumentExtraction(
            attachmentID: "a", version: DocumentExtractionLimits.version, format: .plainText,
            encoding: "utf-8", chunks: [], sourceUnitCount: 1, pendingOCRPages: []
        )
        let next = DocumentExtraction(
            attachmentID: "a", version: DocumentExtractionLimits.version, format: .plainText,
            encoding: "utf-8", chunks: [DocumentTextChunk(ordinal: 0, position: .lines(start: 1, end: 1), text: "fresh")],
            sourceUnitCount: 1, pendingOCRPages: []
        )
        XCTAssertEqual(try previous.mergingContinuation(next, startingOCRAt: 5), next)
    }

    // MARK: - Helpers

    private static func makeSinglePagePDF() throws -> Data {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
        return renderer.pdfData { context in
            context.beginPage()
            "Everly 缩略图验证".draw(
                at: CGPoint(x: 40, y: 60),
                withAttributes: [.font: UIFont.systemFont(ofSize: 24)]
            )
        }
    }

    @MainActor
    private struct Fixture {
        let dependencies: AppDependencies
        let rootURL: URL

        init() throws {
            rootURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("EverlyDocumentThumbnailTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
            dependencies = try AppDependencies.inMemory(applicationSupportURL: rootURL)
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: rootURL)
        }
    }
}
