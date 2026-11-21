import Foundation
import SwiftData

@Model
final class MomentMetadataRecord {
    @Attribute(.unique) var momentID: String
    var kindRawValue: String?
    var pendingImagePrompt: String?

    init(momentID: String, kind: MomentKind?, pendingImagePrompt: String?) {
        self.momentID = momentID
        kindRawValue = kind?.rawValue
        self.pendingImagePrompt = pendingImagePrompt
    }

    @MainActor
    static func find(momentID: String, in context: ModelContext) throws -> MomentMetadataRecord? {
        var query = FetchDescriptor<MomentMetadataRecord>(predicate: #Predicate { $0.momentID == momentID })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }

    @MainActor
    static func stage(for moment: EverlyMoment, in context: ModelContext) throws {
        let prompt = moment.pendingImagePrompt
        let hasMetadata = moment.kind != nil || prompt != nil
        if let record = try find(momentID: moment.id, in: context) {
            if hasMetadata {
                record.kindRawValue = moment.kind?.rawValue
                record.pendingImagePrompt = prompt
            } else {
                context.delete(record)
            }
        } else if hasMetadata {
            context.insert(MomentMetadataRecord(momentID: moment.id, kind: moment.kind, pendingImagePrompt: prompt))
        }
    }

    func apply(to moment: inout EverlyMoment) {
        moment.kind = kindRawValue.flatMap(MomentKind.init(rawValue:))
        moment.pendingImagePrompt = pendingImagePrompt
    }

    @MainActor
    static func delete(momentIDs: Set<String>? = nil, in context: ModelContext) throws {
        guard let momentIDs else {
            try context.fetch(FetchDescriptor<MomentMetadataRecord>()).forEach(context.delete)
            return
        }
        let ids = Array(momentIDs)
        let batchSize = 150
        for offset in stride(from: 0, to: ids.count, by: batchSize) {
            let batch = Array(ids[offset..<min(offset + batchSize, ids.count)])
            let query = FetchDescriptor<MomentMetadataRecord>(predicate: #Predicate { batch.contains($0.momentID) })
            try context.fetch(query).forEach(context.delete)
        }
    }
}
