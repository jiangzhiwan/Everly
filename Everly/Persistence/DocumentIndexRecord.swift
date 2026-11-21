import Foundation
import SwiftData

/// Rebuildable local vectors. No text, network configuration or prompts are stored here.
@Model
final class DocumentIndexRecord {
    @Attribute(.unique) var attachmentID: String
    var formatVersion: Int
    var sourceUpdatedAt: Date
    var revision: String
    @Attribute(.externalStorage) var payload: Data
    var payloadByteCount: Int
    var createdAt: Date
    var updatedAt: Date

    init(attachmentID: String, sourceUpdatedAt: Date, payload: Data, now: Date) {
        self.attachmentID = attachmentID
        self.sourceUpdatedAt = sourceUpdatedAt
        formatVersion = DocumentIndexSnapshot.formatVersion
        revision = UUID().uuidString
        self.payload = payload
        payloadByteCount = payload.count
        createdAt = now
        updatedAt = now
    }

    func replace(with payload: Data, sourceUpdatedAt: Date, now: Date) {
        self.sourceUpdatedAt = sourceUpdatedAt
        formatVersion = DocumentIndexSnapshot.formatVersion
        revision = UUID().uuidString
        self.payload = payload
        payloadByteCount = payload.count
        updatedAt = now
    }

    @MainActor
    static func find(id: String, in context: ModelContext) throws -> DocumentIndexRecord? {
        var query = FetchDescriptor<DocumentIndexRecord>(predicate: #Predicate { $0.attachmentID == id })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }

    @MainActor
    static func delete(for attachments: [AttachmentRecord], in context: ModelContext) throws {
        let fileKind = AttachmentKind.file.rawValue
        let ids = attachments.filter { $0.kindRawValue == fileKind }.map(\.id)
        let batchSize = 200
        for offset in stride(from: 0, to: ids.count, by: batchSize) {
            let batch = Array(ids[offset..<min(offset + batchSize, ids.count)])
            let query = FetchDescriptor<DocumentIndexRecord>(predicate: #Predicate { batch.contains($0.attachmentID) })
            try context.fetch(query).forEach(context.delete)
        }
    }
}
