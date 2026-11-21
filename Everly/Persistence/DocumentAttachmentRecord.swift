import Foundation
import SwiftData

/// Added in V3 without changing the historical AttachmentRecord schemas.
@Model
final class DocumentAttachmentRecord {
    @Attribute(.unique) var id: String
    var originalFilename: String
    var formatRawValue: String
    var createdAt: Date
    var updatedAt: Date
    var dataVersion: Int

    init(_ metadata: DocumentAttachmentMetadata) {
        id = metadata.id
        originalFilename = metadata.originalFilename
        formatRawValue = metadata.format.rawValue
        createdAt = metadata.createdAt
        updatedAt = metadata.updatedAt
        dataVersion = metadata.dataVersion
    }

    func metadata() throws -> DocumentAttachmentMetadata {
        guard dataVersion == DocumentAttachmentMetadata.currentDataVersion,
              let format = DocumentFormat(rawValue: formatRawValue) else {
            throw EverlyError.persistenceFailed
        }
        let metadata = DocumentAttachmentMetadata(
            id: id, originalFilename: originalFilename, format: format,
            createdAt: createdAt, updatedAt: updatedAt, dataVersion: dataVersion
        )
        guard metadata.hasValidFilename, metadata.updatedAt >= metadata.createdAt else {
            throw EverlyError.persistenceFailed
        }
        return metadata
    }

    @MainActor
    static func find(id: String, in context: ModelContext) throws -> DocumentAttachmentRecord? {
        var query = FetchDescriptor<DocumentAttachmentRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }

    @MainActor
    static func forAttachments(_ attachments: [AttachmentRecord], in context: ModelContext) throws -> [DocumentAttachmentRecord] {
        let fileKind = AttachmentKind.file.rawValue
        let ids = attachments.filter { $0.kindRawValue == fileKind }.map(\.id)
        let queryBatchSize = 200
        var records: [DocumentAttachmentRecord] = []
        for offset in stride(from: 0, to: ids.count, by: queryBatchSize) {
            let batch = Array(ids[offset..<min(offset + queryBatchSize, ids.count)])
            let query = FetchDescriptor<DocumentAttachmentRecord>(predicate: #Predicate { batch.contains($0.id) })
            records += try context.fetch(query)
        }
        return records
    }
}
