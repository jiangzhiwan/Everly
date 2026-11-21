import Foundation
import SwiftData

/// Derived, rebuildable extraction for one imported document, added in V7.
/// The original file and its display metadata stay owned by the attachment records.
@Model
final class DocumentExtractionRecord {
    @Attribute(.unique) var attachmentID: String
    var extractionVersion: Int
    var formatRawValue: String
    var extractionJSON: Data
    var createdAt: Date
    var updatedAt: Date

    init(extraction: DocumentExtraction, savedAt: Date) {
        attachmentID = extraction.attachmentID
        extractionVersion = extraction.version
        formatRawValue = extraction.format.rawValue
        self.extractionJSON = (try? JSONEncoder().encode(extraction)) ?? Data()
        createdAt = savedAt
        updatedAt = savedAt
    }

    /// A damaged or outdated payload yields nil: extraction is derived data, never authoritative.
    func extraction() -> DocumentExtraction? {
        guard extractionVersion == DocumentExtractionLimits.version,
              let decoded = try? JSONDecoder().decode(DocumentExtraction.self, from: extractionJSON),
              decoded.attachmentID == attachmentID,
              decoded.version == extractionVersion,
              decoded.format.rawValue == formatRawValue else {
            return nil
        }
        return decoded
    }

    @MainActor
    static func find(id: String, in context: ModelContext) throws -> DocumentExtractionRecord? {
        var query = FetchDescriptor<DocumentExtractionRecord>(predicate: #Predicate { $0.attachmentID == id })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }

    @MainActor
    static func forAttachments(_ attachments: [AttachmentRecord], in context: ModelContext) throws -> [DocumentExtractionRecord] {
        let fileKind = AttachmentKind.file.rawValue
        let ids = attachments.filter { $0.kindRawValue == fileKind }.map(\.id)
        let queryBatchSize = 200
        var records: [DocumentExtractionRecord] = []
        for offset in stride(from: 0, to: ids.count, by: queryBatchSize) {
            let batch = Array(ids[offset..<min(offset + queryBatchSize, ids.count)])
            let query = FetchDescriptor<DocumentExtractionRecord>(predicate: #Predicate { batch.contains($0.attachmentID) })
            records += try context.fetch(query)
        }
        return records
    }
}
