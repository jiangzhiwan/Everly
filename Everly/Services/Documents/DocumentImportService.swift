import Foundation
import UniformTypeIdentifiers

/// The pending state of one user-selected document before it joins a message.
struct PendingChatDocument: Identifiable, Equatable, Sendable {
    let id: String
    let originalFilename: String
    let format: DocumentFormat
    let data: Data

    /// A stable display label for trays and cards; user content never enters localization tables.
    var displayName: String { originalFilename }
}

enum DocumentImportError: Error, Equatable {
    case unreadable
    case tooLarge
    case unsupportedFormat
    case empty
    case parsingFailed
    case cancelled
}

/// A bounded file-picker gateway. Reads security-scoped bytes and validates the
/// declared type against content before any parser runs.
protocol DocumentImporting: Sendable {
    func prepareDocument(at url: URL) async throws -> PendingChatDocument
    /// Re-parses a stored document, optionally resuming the PDF OCR window.
    func parse(
        _ document: PendingChatDocument, attachmentID: String, startingOCRAt firstOCRPage: Int,
        reportProgress: DocumentProgressReporter?
    ) async throws -> DocumentExtraction
    func supportedTypes() -> [UTType]
}

extension DocumentImporting {
    func parse(_ document: PendingChatDocument, attachmentID: String) async throws -> DocumentExtraction {
        try await parse(document, attachmentID: attachmentID, startingOCRAt: 1, reportProgress: nil)
    }
}

actor DocumentImportService: DocumentImporting {
    private enum Limits {
        static let maximumBytes = DocumentAttachmentLimits.maximumBytes
    }

    private let textParser: any DocumentParsing
    private let pdfParser: any DocumentParsing
    private let officeParser: any DocumentParsing

    init(
        textParser: any DocumentParsing = TextDocumentParser(),
        pdfParser: any DocumentParsing = PDFDocumentParser(),
        officeParser: any DocumentParsing = OfficeDocumentParser()
    ) {
        self.textParser = textParser
        self.pdfParser = pdfParser
        self.officeParser = officeParser
    }

    nonisolated func supportedTypes() -> [UTType] {
        let types: [UTType] = [.plainText, .utf8PlainText, .json, .commaSeparatedText, .pdf, .sourceCode]
        return types + ["md", "markdown", "log", "docx", "xlsx", "pptx"].compactMap { UTType(filenameExtension: $0) }
    }

    func prepareDocument(at url: URL) throws -> PendingChatDocument {
        try Task.checkCancellation()
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }

        let filename = url.lastPathComponent
        guard let declared = declaredFormat(filename: filename, url: url) else {
            throw DocumentImportError.unsupportedFormat
        }

        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let read = try handle.read(upToCount: Limits.maximumBytes + 1) ?? Data()
            guard read.count <= Limits.maximumBytes else { throw DocumentImportError.tooLarge }
            guard !read.isEmpty else { throw DocumentImportError.empty }
            data = read
        } catch let error as DocumentImportError {
            throw error
        } catch {
            throw DocumentImportError.unreadable
        }

        try Task.checkCancellation()
        guard contentMatches(data: data, declared: declared) else {
            throw DocumentImportError.unsupportedFormat
        }
        return PendingChatDocument(
            id: UUID().uuidString,
            originalFilename: filename,
            format: declared,
            data: data
        )
    }

    /// `startingOCRAt` only affects PDFs; other formats ignore the window.
    func parse(
        _ document: PendingChatDocument, attachmentID: String, startingOCRAt firstOCRPage: Int,
        reportProgress: DocumentProgressReporter?
    ) async throws -> DocumentExtraction {
        let metadata = DocumentAttachmentMetadata(
            attachmentID: attachmentID,
            originalFilename: document.originalFilename,
            format: document.format,
            importedAt: .now
        )
        let parser: any DocumentParsing
        switch document.format {
        case .pdf: parser = pdfParser
        case .plainText, .markdown, .json, .sourceText, .csv: parser = textParser
        case .docx, .xlsx, .pptx: parser = officeParser
        }
        do {
            return try await parser.parse(
                data: document.data, metadata: metadata, startingOCRAt: firstOCRPage, reportProgress: reportProgress
            )
        } catch let error as DocumentParsingError {
            _ = error
            throw DocumentImportError.parsingFailed
        } catch is CancellationError {
            throw DocumentImportError.cancelled
        }
    }

    /// Extension and MIME mapping produce an intent; content signatures must confirm it.
    private func declaredFormat(filename: String, url: URL) -> DocumentFormat? {
        let extensionFormat: DocumentFormat?
        let pathExtension = (filename as NSString).pathExtension.lowercased()
        switch pathExtension {
        case "txt", "log": extensionFormat = .plainText
        case "md", "markdown": extensionFormat = .markdown
        case "json": extensionFormat = .json
        case "csv": extensionFormat = .csv
        case "pdf": extensionFormat = .pdf
        case "docx": extensionFormat = .docx
        case "xlsx": extensionFormat = .xlsx
        case "pptx": extensionFormat = .pptx
        case "doc", "xls", "ppt", "zip": return nil
        case "swift", "py", "js", "ts", "java", "kt", "go", "rs", "c", "h", "cpp", "rb", "sh": extensionFormat = .sourceText
        default: extensionFormat = nil
        }
        if let extensionFormat { return extensionFormat }

        // Files with no usable extension fall back to a content-sniffed text family.
        let resourceType = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        if let type = resourceType {
            if type.conforms(to: .json) { return .json }
            if type.conforms(to: .commaSeparatedText) { return .csv }
            if type.conforms(to: .pdf) { return .pdf }
            if type.conforms(to: .sourceCode) { return .sourceText }
            if type.conforms(to: .plainText) { return .plainText }
        }
        return nil
    }

    private func contentMatches(data: Data, declared: DocumentFormat) -> Bool {
        switch declared {
        case .pdf:
            return data.starts(with: Data("%PDF-".utf8))
        case .json, .plainText, .markdown, .sourceText, .csv:
            // Any parser-acceptable text passes; the parser itself rejects binary and bad encodings.
            return !data.isEmpty
        case .docx:
            return OOXMLZipArchive.hasMember(data, named: "word/document.xml")
        case .xlsx:
            return OOXMLZipArchive.hasMember(data, named: "xl/workbook.xml")
        case .pptx:
            return OOXMLZipArchive.hasMember(data, named: "ppt/presentation.xml")
        }
    }
}
