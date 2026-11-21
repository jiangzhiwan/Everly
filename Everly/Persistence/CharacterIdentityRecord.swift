import Foundation
import SwiftData

/// Separate from the legacy character table so migrations do not rewrite formal cores.
@Model
final class CharacterIdentityRecord {
    @Attribute(.unique) var characterID: String
    var version: Int
    var payload: Data

    init(characterID: String, identity: CharacterIdentity) throws {
        self.characterID = characterID
        version = 1
        payload = try JSONEncoder().encode(identity)
    }

    func value() throws -> CharacterIdentity {
        guard version == 1 else { throw EverlyError.persistenceFailed }
        do {
            let identity = try JSONDecoder().decode(CharacterIdentity.self, from: payload)
            guard identity.isAdult, identity.fitsTextLimits else { throw EverlyError.persistenceFailed }
            return identity
        } catch {
            throw EverlyError.persistenceFailed
        }
    }

    @MainActor
    static func find(characterID: String, in context: ModelContext) throws -> CharacterIdentityRecord? {
        var query = FetchDescriptor<CharacterIdentityRecord>(predicate: #Predicate { $0.characterID == characterID })
        query.fetchLimit = 1
        return try context.fetch(query).first
    }
}
