import Foundation
import SwiftData

/// Derived index entries. Payloads contain embeddings and their validation metadata.
@Model
final class VisibleContentVectorRecord {
    static let maximumPayloadBytes = 16 * 1_024

    @Attribute(.unique) var id: String
    var ownerID: String
    var conversationID: String?
    var attachmentID: String?
    var isMoment: Bool
    @Attribute(.externalStorage) var payload: Data
    var payloadByteCount: Int

    init(id: String, ownerID: String, conversationID: String?, attachmentID: String?, payload: Data) {
        self.id = id
        self.ownerID = ownerID
        self.conversationID = conversationID
        self.attachmentID = attachmentID
        isMoment = conversationID == nil
        self.payload = payload
        payloadByteCount = payload.count
    }

    func replace(with payload: Data) {
        self.payload = payload
        payloadByteCount = payload.count
    }

    @MainActor
    static func delete(
        messageIDs: [String] = [], conversationIDs: [String] = [],
        attachmentIDs: [String] = [], momentIDs: [String] = [], in context: ModelContext
    ) throws {
        try delete(messageIDs, in: context) { ids in
            #Predicate { !$0.isMoment && ids.contains($0.ownerID) }
        }
        try delete(conversationIDs, in: context) { ids in
            #Predicate { $0.conversationID.flatMap { ids.contains($0) } == true }
        }
        try delete(attachmentIDs, in: context) { ids in
            #Predicate { $0.attachmentID.flatMap { ids.contains($0) } == true }
        }
        try delete(momentIDs, in: context) { ids in
            #Predicate { $0.isMoment && ids.contains($0.ownerID) }
        }
    }

    @MainActor
    private static func delete(
        _ ids: [String], in context: ModelContext,
        matching predicate: ([String]) -> Predicate<VisibleContentVectorRecord>
    ) throws {
        let batchSize = 200
        for offset in stride(from: 0, to: ids.count, by: batchSize) {
            let batch = Array(ids[offset..<min(offset + batchSize, ids.count)])
            try context.fetch(FetchDescriptor(predicate: predicate(batch))).forEach(context.delete)
        }
    }
}
