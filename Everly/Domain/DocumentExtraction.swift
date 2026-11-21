import Foundation

enum DocumentExtractionLimits {
    static let version = 1
    static let maximumTextBytes = 4 * 1_024 * 1_024
    static let maximumChunks = 4_096
    static let chunkCharacters = 1_500
    static let maximumCSVRows = 50_000
    static let maximumCSVColumns = 256
    static let maximumCSVCellCharacters = 32_768
    static let maximumPDFPages = 200
    static let maximumOCRPages = 20
    static let maximumOCRDimension = 2_048
    static let maximumOfficeMembers = 2_000
    static let maximumOfficeMemberBytes = 32 * 1_024 * 1_024
    static let maximumXLSXSheets = 256
    static let maximumOfficeSlides = 500
}

/// Locations refer to the original source, before chunking and prompt assembly.
enum DocumentSourcePosition: Equatable, Codable, Sendable {
    case lines(start: Int, end: Int)
    case csv(row: Int, startColumn: Int, endColumn: Int)
    case pdf(page: Int, method: PDFTextMethod)
    case docxParagraph(start: Int, end: Int)
    case docxTable(row: Int)
    case xlsx(sheet: Int, sheetName: String, row: Int)
    case pptxSlide(slide: Int)
}

enum PDFTextMethod: String, Equatable, Codable, Sendable { case textLayer, ocr }

enum DocumentProcessingProgress: Equatable, Sendable {
    case parsing
    case ocr(completedPages: Int, windowSize: Int)
}

typealias DocumentProgressReporter = @Sendable (DocumentProcessingProgress) async -> Void

struct DocumentTextChunk: Equatable, Codable, Sendable, Identifiable {
    let ordinal: Int
    let position: DocumentSourcePosition
    let text: String

    var id: Int { ordinal }
}

/// Failed or cancelled parses do not return success; PDF OCR windows expose every pending page.
struct DocumentExtraction: Equatable, Codable, Sendable {
    let attachmentID: String
    let version: Int
    let format: DocumentFormat
    let encoding: String
    let chunks: [DocumentTextChunk]
    let sourceUnitCount: Int
    var pendingOCRPages: [Int] = []

    var hasCompleteTextCoverage: Bool { pendingOCRPages.isEmpty }

    /// Merges an OCR continuation window into the previous extraction.
    /// Keeps fresh text layers and earlier OCR because Vision may miss text
    /// found in the original PDF. Chunk order within each source is preserved.
    /// If the combined result exceeds the budget, the previous pass stays usable.
    func mergingContinuation(
        _ next: DocumentExtraction, startingOCRAt firstOCRPage: Int
    ) throws -> DocumentExtraction {
        guard format == .pdf, firstOCRPage > 1 else { return next }
        let previousOCR = chunks.filter { chunk in
            guard case .pdf(let page, .ocr) = chunk.position else { return false }
            return page < firstOCRPage
        }
        let combined = next.chunks + previousOCR
        guard combined.count <= DocumentExtractionLimits.maximumChunks else {
            throw DocumentParsingError.structureLimitExceeded
        }
        var textBytes = 0
        for chunk in combined {
            try Task.checkCancellation()
            textBytes += chunk.text.utf8.count
            guard textBytes <= DocumentExtractionLimits.maximumTextBytes else {
                throw DocumentParsingError.textLimitExceeded
            }
        }

        let renumbered = combined
            .sorted { lhs, rhs in
                let lhsPage = pdfPage(of: lhs.position)
                let rhsPage = pdfPage(of: rhs.position)
                if lhsPage != rhsPage { return lhsPage < rhsPage }
                if isOCR(lhs.position) != isOCR(rhs.position) { return !isOCR(lhs.position) }
                return lhs.ordinal < rhs.ordinal
            }
            .enumerated()
            .map { offset, chunk in
                DocumentTextChunk(ordinal: offset, position: chunk.position, text: chunk.text)
            }

        // The parser omits OCR chunks for blank pages and for results that
        // match the text layer. Pending pages track coverage independently.
        let previousPendingPages = Set(pendingOCRPages)
        return DocumentExtraction(
            attachmentID: next.attachmentID,
            version: next.version,
            format: next.format,
            encoding: next.encoding,
            chunks: renumbered,
            sourceUnitCount: next.sourceUnitCount,
            pendingOCRPages: next.pendingOCRPages.filter { previousPendingPages.contains($0) }
        )
    }

    private func pdfPage(of position: DocumentSourcePosition) -> Int {
        if case .pdf(let page, _) = position { return page }
        return Int.max
    }

    private func isOCR(_ position: DocumentSourcePosition) -> Bool {
        if case .pdf(_, .ocr) = position { return true }
        return false
    }
}

enum DocumentParsingError: Error, Equatable, Sendable {
    case empty, tooLarge, unsupportedFormat, invalidEncoding, binaryContent, invalidJSON, malformedCSV
    case textLimitExceeded, structureLimitExceeded
    case invalidPDF, encryptedPDF, ocrUnavailable, ocrFailed
    case invalidOOXML
}
