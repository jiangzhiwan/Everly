import CoreGraphics
import Foundation
import PDFKit
import Vision

/// All pages contribute their text layers; at most 20 selected pages also receive real OCR.
/// Pages outside that OCR window remain explicitly incomplete, even if they have some text.
actor PDFDocumentParser: DocumentParsing {
    func parse(data: Data, metadata: DocumentAttachmentMetadata) async throws -> DocumentExtraction {
        try await parse(data: data, metadata: metadata, startingOCRAt: 1)
    }

    func parse(
        data: Data, metadata: DocumentAttachmentMetadata, startingOCRAt firstOCRPage: Int,
        reportProgress: DocumentProgressReporter? = nil
    ) async throws -> DocumentExtraction {
        try Task.checkCancellation()
        guard metadata.hasValidFilename, metadata.format == .pdf else { throw DocumentParsingError.unsupportedFormat }
        guard !data.isEmpty else { throw DocumentParsingError.empty }
        guard data.count <= DocumentAttachmentLimits.maximumBytes else { throw DocumentParsingError.tooLarge }
        guard data.starts(with: Data("%PDF-".utf8)), let document = PDFDocument(data: data) else {
            throw DocumentParsingError.invalidPDF
        }
        guard !document.isEncrypted, !document.isLocked else { throw DocumentParsingError.encryptedPDF }
        guard document.pageCount > 0 else { throw DocumentParsingError.empty }
        guard document.pageCount <= DocumentExtractionLimits.maximumPDFPages else {
            throw DocumentParsingError.structureLimitExceeded
        }
        guard (1...document.pageCount).contains(firstOCRPage) else { throw DocumentParsingError.invalidPDF }
        let lastOCRPage = min(document.pageCount, firstOCRPage + DocumentExtractionLimits.maximumOCRPages - 1)
        let ocrWindow = firstOCRPage...lastOCRPage
        await reportProgress?(.ocr(completedPages: 0, windowSize: ocrWindow.count))
        var chunks: [DocumentTextChunk] = []
        var textBytes = 0
        var pendingPages: [Int] = []
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index) else { throw DocumentParsingError.invalidPDF }
            try autoreleasepool {
                let sourcePage = index + 1
                let layer = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                try Self.append(layer, page: sourcePage, method: .textLayer, chunks: &chunks, textBytes: &textBytes)
                if ocrWindow.contains(sourcePage) {
                    let recognized = try Self.recognize(page)
                    if Self.normalized(recognized) != Self.normalized(layer) {
                        try Self.append(recognized, page: sourcePage, method: .ocr, chunks: &chunks, textBytes: &textBytes)
                    }
                } else {
                    pendingPages.append(sourcePage)
                }
            }
            if ocrWindow.contains(index + 1) {
                try Task.checkCancellation()
                await reportProgress?(.ocr(completedPages: index + 2 - firstOCRPage, windowSize: ocrWindow.count))
            }
        }
        try Task.checkCancellation()
        guard !chunks.isEmpty || !pendingPages.isEmpty else { throw DocumentParsingError.empty }
        return DocumentExtraction(
            attachmentID: metadata.id, version: DocumentExtractionLimits.version, format: .pdf,
            encoding: "PDF text + Vision OCR", chunks: chunks, sourceUnitCount: document.pageCount,
            pendingOCRPages: pendingPages
        )
    }

    private static func append(
        _ text: String, page: Int, method: PDFTextMethod, chunks: inout [DocumentTextChunk], textBytes: inout Int
    ) throws {
        guard !text.isEmpty else { return }
        guard text.utf8.count <= DocumentExtractionLimits.maximumTextBytes - textBytes else {
            throw DocumentParsingError.textLimitExceeded
        }
        textBytes += text.utf8.count
        var remaining = text[...]
        while !remaining.isEmpty {
            try Task.checkCancellation()
            guard chunks.count < DocumentExtractionLimits.maximumChunks else {
                throw DocumentParsingError.structureLimitExceeded
            }
            let part = remaining.prefix(DocumentExtractionLimits.chunkCharacters)
            chunks.append(DocumentTextChunk(
                ordinal: chunks.count, position: .pdf(page: page, method: method), text: String(part)
            ))
            remaining = remaining.dropFirst(part.count)
        }
    }

    private static func recognize(_ page: PDFPage) throws -> String {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.preferBackgroundProcessing = true
        do {
            let supported = try request.supportedRecognitionLanguages()
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"].filter(supported.contains)
            guard !request.recognitionLanguages.isEmpty else { throw DocumentParsingError.ocrUnavailable }
        } catch is DocumentParsingError { throw DocumentParsingError.ocrUnavailable }
        catch { throw DocumentParsingError.ocrUnavailable }
        let image = try render(page)
        let handler = VNImageRequestHandler(cgImage: image)
        do {
            try handler.perform([request])
        } catch {
            try Task.checkCancellation()
            throw DocumentParsingError.ocrFailed
        }
        // Native Vision work is synchronous and bounded to one page. Discard it if cancellation arrived.
        try Task.checkCancellation()
        let observations = request.results ?? []
        return observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func render(_ page: PDFPage) throws -> CGImage {
        guard let reference = page.pageRef else { throw DocumentParsingError.invalidPDF }
        let bounds = page.bounds(for: .cropBox)
        guard bounds.origin.x.isFinite, bounds.origin.y.isFinite,
              bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else {
            throw DocumentParsingError.invalidPDF
        }
        let scale = min(CGFloat(DocumentExtractionLimits.maximumOCRDimension) / max(bounds.width, bounds.height), 3)
        let width = max(1, Int(ceil(bounds.width * scale)))
        let height = max(1, Int(ceil(bounds.height * scale)))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw DocumentParsingError.ocrFailed }
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(target)
        context.concatenate(reference.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(reference)
        guard let image = context.makeImage() else { throw DocumentParsingError.ocrFailed }
        return image
    }

    private static func normalized(_ text: String) -> String {
        text.filter { !$0.isWhitespace }.lowercased()
    }
}
