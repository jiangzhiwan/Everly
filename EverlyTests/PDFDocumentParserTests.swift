import PDFKit
import UIKit
import XCTest
@testable import Everly

@MainActor
final class PDFDocumentParserTests: XCTestCase {
    private let metadata = DocumentAttachmentMetadata(
        attachmentID: "pdf-fixture", originalFilename: "fixture.pdf", format: .pdf, importedAt: .now
    )
    private let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)

    func testNativeScannedAndMixedPagesKeepTheirSourcePositions() async throws {
        let scan = UIGraphicsImageRenderer(bounds: bounds).image { _ in
            UIColor.white.setFill()
            UIRectFill(bounds)
            draw("EVERLY SCAN 4207", at: CGPoint(x: 40, y: 220))
        }
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            draw("TEXT LAYER 3091", at: CGPoint(x: 40, y: 120))
            context.beginPage()
            scan.draw(in: bounds)
            context.beginPage()
            scan.draw(in: bounds)
            draw("Footer 1234", at: CGPoint(x: 40, y: 720))
        }

        let result = try await PDFDocumentParser().parse(data: data, metadata: metadata)
        XCTAssertEqual(result.sourceUnitCount, 3)
        XCTAssertTrue(result.hasCompleteTextCoverage)
        assertChunk(result, page: 1, method: .textLayer, contains: "3091")
        assertChunk(result, page: 2, method: .ocr, contains: "4207")
        assertChunk(result, page: 3, method: .ocr, contains: "4207")
        assertChunk(result, page: 3, method: .textLayer, contains: "Footer 1234")
    }

    func testOCRContinuationClearsPendingPagesAfterBothWindowsComplete() async throws {
        let windowSize = DocumentExtractionLimits.maximumOCRPages
        let finalPage = windowSize + 1
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for page in 1...finalPage {
                context.beginPage()
                draw("PAGE \(page)", at: CGPoint(x: 40, y: 120))
            }
        }
        let parser = PDFDocumentParser()
        let first = try await parser.parse(data: data, metadata: metadata)
        XCTAssertEqual(first.pendingOCRPages, [finalPage])
        XCTAssertFalse(first.hasCompleteTextCoverage)
        assertChunk(first, page: finalPage, method: .textLayer, contains: "PAGE \(finalPage)")

        let progress = PDFProgressRecorder()
        let last = try await parser.parse(data: data, metadata: metadata, startingOCRAt: finalPage) {
            await progress.record($0)
        }
        let updates = await progress.updates
        XCTAssertEqual(updates, [.ocr(completedPages: 0, windowSize: 1), .ocr(completedPages: 1, windowSize: 1)])
        XCTAssertEqual(last.pendingOCRPages, Array(1...windowSize))
        let merged = try first.mergingContinuation(last, startingOCRAt: finalPage)
        XCTAssertEqual(merged.sourceUnitCount, finalPage)
        XCTAssertTrue(merged.hasCompleteTextCoverage)
        for page in 1...finalPage {
            XCTAssertTrue(merged.chunks.contains {
                ($0.position == .pdf(page: page, method: .textLayer)
                    || $0.position == .pdf(page: page, method: .ocr))
                    && $0.text.contains("PAGE \(page)")
            }, "Missing text on page \(page) after OCR continuation")
        }
    }

    func testRejectsEncryptedInvalidAndOversizePageCount() async throws {
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            draw("TEXT LAYER 3091", at: CGPoint(x: 40, y: 120))
        }
        let document = try XCTUnwrap(PDFDocument(data: data))
        let encrypted = try XCTUnwrap(document.dataRepresentation(options: [
            PDFDocumentWriteOption.userPasswordOption: "fixture-password",
            PDFDocumentWriteOption.ownerPasswordOption: "fixture-owner"
        ]))
        let tooManyPages = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for _ in 0...DocumentExtractionLimits.maximumPDFPages {
                context.beginPage()
            }
        }
        let parser = PDFDocumentParser()
        for (fixture, expected) in [
            (encrypted, DocumentParsingError.encryptedPDF),
            (Data("not a PDF".utf8), .invalidPDF),
            (tooManyPages, .structureLimitExceeded)
        ] {
            do {
                _ = try await parser.parse(data: fixture, metadata: metadata)
                XCTFail("Expected \(expected)")
            } catch let actual as DocumentParsingError {
                XCTAssertEqual(actual, expected)
            }
        }
    }

    func testCancelledOCRStopsAfterLastCompletedPage() async throws {
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for page in 1...3 {
                context.beginPage()
                draw("TRANSIT PAGE \(page)", at: CGPoint(x: 40, y: 120))
            }
        }
        let progress = PDFProgressRecorder()
        let parser = PDFDocumentParser()
        let metadata = metadata
        let task = Task {
            try await parser.parse(data: data, metadata: metadata, startingOCRAt: 1) { update in
                await progress.record(update)
                if update == .ocr(completedPages: 1, windowSize: 3) {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        do {
            _ = try await task.value
            XCTFail("The cancelled pass returned an extraction")
        } catch is CancellationError {
            let updates = await progress.updates
            XCTAssertEqual(updates, [.ocr(completedPages: 0, windowSize: 3), .ocr(completedPages: 1, windowSize: 3)])
        }
    }

    private func draw(_ text: String, at point: CGPoint) {
        text.draw(at: point, withAttributes: [
            .font: UIFont.systemFont(ofSize: 34),
            .foregroundColor: UIColor.black
        ])
    }

    private func assertChunk(
        _ result: DocumentExtraction, page: Int, method: PDFTextMethod, contains text: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(result.chunks.contains {
            $0.position == .pdf(page: page, method: method) && $0.text.contains(text)
        }, "Missing expected \(method) text on page \(page)", file: file, line: line)
    }
}

private actor PDFProgressRecorder {
    private(set) var updates: [DocumentProcessingProgress] = []

    func record(_ progress: DocumentProcessingProgress) {
        updates.append(progress)
    }
}
