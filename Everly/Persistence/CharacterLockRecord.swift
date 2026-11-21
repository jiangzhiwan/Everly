import Foundation
import SwiftData

@Model
final class CharacterLockRecord {
    @Attribute(.unique) var characterID: String
    var lockedAt: Date
    var sourceRawValue: String
    var dataVersion: Int

    init(_ lock: CharacterLock) {
        characterID = lock.characterID
        lockedAt = lock.lockedAt
        sourceRawValue = lock.source.rawValue
        dataVersion = lock.dataVersion
    }

    func lock() throws -> CharacterLock {
        guard dataVersion == CharacterLock.currentDataVersion,
              let source = CharacterCreationSource(rawValue: sourceRawValue) else {
            throw EverlyError.persistenceFailed
        }
        return CharacterLock(characterID: characterID, lockedAt: lockedAt, source: source)
    }

    @MainActor
    static func find(characterID: String, in context: ModelContext) throws -> CharacterLockRecord? {
        var query = FetchDescriptor<CharacterLockRecord>(predicate: #Predicate { $0.characterID == characterID })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }
}
