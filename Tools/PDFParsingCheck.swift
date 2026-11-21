import CoreGraphics
import CoreText
import Foundation
import PDFKit

@main
struct PDFParsingCheck {
    private enum Failure: Error { case check(String) }

    static func main() async throws {
        let parser = PDFDocumentParser()
        let data = try makePDF(pages: 3) { context, page in
            if page == 0 { draw("TEXT LAYER 3091", in: context, y: 650) }
            if page == 1 { context.draw(try scan(), in: CGRect(x: 0, y: 0, width: 612, height: 792)) }
            if page == 2 {
                context.draw(try scan(), in: CGRect(x: 0, y: 0, width: 612, height: 792))
                draw("Footer 1234", in: context, y: 40)
            }
        }
        let output = try await parser.parse(data: data, metadata: metadata)
        try expect(output.hasCompleteTextCoverage && output.sourceUnitCount == 3, "PDF coverage or page count changed")
        try expect(output.chunks.contains { $0.position == .pdf(page: 1, method: .textLayer) && $0.text.contains("3091") },
                   "Native PDF text lost source page")
        try expect(output.chunks.contains { $0.position == .pdf(page: 2, method: .ocr) && $0.text.contains("4207") },
                   "Real scanned PDF OCR did not recover text")
        try expect(output.chunks.contains { $0.position == .pdf(page: 3, method: .ocr) && $0.text.contains("4207") },
                   "Text footer prevented OCR of a mixed page")
        let fullText = output.chunks.map(\.text).joined(separator: "\n")
        try expect(fullText.contains("Footer 1234"), "Mixed PDF lost the text layer")

        let long = try makePDF(pages: 21) { context, page in draw("PAGE \(page + 1)", in: context, y: 650) }
        let first = try await parser.parse(data: long, metadata: metadata)
        try expect(first.pendingOCRPages == [21] && !first.hasCompleteTextCoverage, "PDF silently skipped pending OCR")
        try expect(first.chunks.contains { $0.position == .pdf(page: 21, method: .textLayer) },
                   "OCR budget discarded later text layers")
        let later = try await parser.parse(data: long, metadata: metadata, startingOCRAt: 21)
        try expect(later.pendingOCRPages == Array(1...20), "Explicit OCR window claimed other pages complete")

        try await reject(parser, data: Data("bad".utf8), error: .invalidPDF)
        try await reject(parser, data: makePDF(pages: 1) { _, _ in }, error: .empty)
        try await reject(parser, data: makePDF(pages: 201) { _, _ in }, error: .structureLimitExceeded)
        let encrypted = try encryptedPDF(data)
        try await reject(parser, data: encrypted, error: .encryptedPDF)
        let task = Task { try await parser.parse(data: data, metadata: metadata) }
        task.cancel()
        do {
            _ = try await task.value
            throw Failure.check("Cancelled PDF completed")
        } catch is CancellationError {}
        print("PDF parsing: native text, real Vision scan and mixed-page OCR, source pages, partial OCR windows, encryption, limits and cancellation passed.")
    }

    private static var metadata: DocumentAttachmentMetadata {
        DocumentAttachmentMetadata(attachmentID: "pdf-fixture", originalFilename: "fixture.pdf", format: .pdf, importedAt: .now)
    }

    private static func makePDF(pages: Int, drawPage: (CGContext, Int) throws -> Void) throws -> Data {
        let buffer = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: buffer),
              let context = CGContext(consumer: consumer, mediaBox: &bounds, nil) else { throw Failure.check("No PDF context") }
        for page in 0..<pages {
            context.beginPDFPage(nil)
            try drawPage(context, page)
            context.endPDFPage()
        }
        context.closePDF()
        return buffer as Data
    }

    private static func draw(_ text: String, in context: CGContext, y: CGFloat) {
        context.saveGState()
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.textPosition = CGPoint(x: 40, y: y)
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 34, nil)
        ])
        CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        context.restoreGState()
    }

    private static func scan() throws -> CGImage {
        guard let context = CGContext(
            data: nil, width: 612, height: 792, bitsPerComponent: 8, bytesPerRow: 612 * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw Failure.check("No scan context") }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 612, height: 792))
        draw("EVERLY SCAN 4207", in: context, y: 550)
        guard let image = context.makeImage() else { throw Failure.check("No scan image") }
        return image
    }

    private static func encryptedPDF(_ data: Data) throws -> Data {
        guard let document = PDFDocument(data: data), let encrypted = document.dataRepresentation(options: [
            PDFDocumentWriteOption.userPasswordOption: "fixture-password",
            PDFDocumentWriteOption.ownerPasswordOption: "fixture-owner"
        ]) else { throw Failure.check("No encrypted fixture") }
        return encrypted
    }

    private static func reject(_ parser: PDFDocumentParser, data: Data, error: DocumentParsingError) async throws {
        do {
            _ = try await parser.parse(data: data, metadata: metadata)
            throw Failure.check("Invalid PDF returned a full extraction")
        } catch let caught as DocumentParsingError {
            try expect(caught == error, "Wrong PDF error: \(caught)")
        }
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure.check(message) }
    }
}
