import Foundation

enum DocumentFormat: String, Codable, Sendable {
    case plainText, markdown, json, sourceText, pdf, docx, csv, xlsx, pptx
}

/// File-specific metadata. The matching attachment owns the original file and its message link.
struct DocumentAttachmentMetadata: Equatable, Codable, Sendable, Identifiable {
    static let currentDataVersion = 1
    static let maximumFilenameBytes = 255

    let id: String
    let originalFilename: String
    let format: DocumentFormat
    let createdAt: Date
    let updatedAt: Date
    let dataVersion: Int

    init(attachmentID: String, originalFilename: String, format: DocumentFormat, importedAt: Date) {
        self.init(
            id: attachmentID, originalFilename: originalFilename, format: format,
            createdAt: importedAt, updatedAt: importedAt, dataVersion: Self.currentDataVersion
        )
    }

    init(id: String, originalFilename: String, format: DocumentFormat,
         createdAt: Date, updatedAt: Date, dataVersion: Int) {
        self.id = id
        self.originalFilename = originalFilename
        self.format = format
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.dataVersion = dataVersion
    }

    /// Store a display name, never a pathname supplied by the file provider.
    var hasValidFilename: Bool {
        !originalFilename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && originalFilename != "." && originalFilename != ".."
            && originalFilename.utf8.count <= Self.maximumFilenameBytes
            && !originalFilename.contains("/") && !originalFilename.contains("\\")
            && originalFilename.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}
