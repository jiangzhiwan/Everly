import Foundation

enum CharacterCreationSource: String, Codable, Sendable {
    case manual, characterCard, assisted, existing
}

/// Existence of the formal character is the lock; this records when and how it was created.
struct CharacterLock: Equatable, Codable, Sendable {
    static let currentDataVersion = 1

    let characterID: String
    let lockedAt: Date
    let source: CharacterCreationSource
    let dataVersion: Int

    init(characterID: String, lockedAt: Date, source: CharacterCreationSource) {
        self.characterID = characterID
        self.lockedAt = lockedAt
        self.source = source
        dataVersion = Self.currentDataVersion
    }
}

struct CharacterActivityPreferences: Equatable, Sendable {
    static let allowedHours = 1...168

    let proactiveEnabled: Bool
    let proactiveMinimum: Int
    let proactiveMaximum: Int
    let momentsEnabled: Bool
    let momentMinimum: Int
    let momentMaximum: Int

    var hasValidProactiveInterval: Bool {
        Self.allowedHours.contains(proactiveMinimum)
            && Self.allowedHours.contains(proactiveMaximum) && proactiveMinimum <= proactiveMaximum
    }

    var hasValidMomentInterval: Bool {
        Self.allowedHours.contains(momentMinimum)
            && Self.allowedHours.contains(momentMaximum) && momentMinimum <= momentMaximum
    }
}

extension EverlyCharacter {
    var activityPreferences: CharacterActivityPreferences {
        CharacterActivityPreferences(
            proactiveEnabled: proactiveMessagesEnabled, proactiveMinimum: proactiveMinimumHours,
            proactiveMaximum: proactiveMaximumHours, momentsEnabled: momentsEnabled,
            momentMinimum: momentMinimumHours, momentMaximum: momentMaximumHours
        )
    }

    /// Allowlist the mutable fields. New fields are locked by default.
    func hasSameLockedDefinition(as existing: Self) -> Bool {
        var candidate = self
        candidate.proactiveMessagesEnabled = existing.proactiveMessagesEnabled
        candidate.proactiveMinimumHours = existing.proactiveMinimumHours
        candidate.proactiveMaximumHours = existing.proactiveMaximumHours
        candidate.nextProactiveMessageAt = existing.nextProactiveMessageAt
        candidate.momentsEnabled = existing.momentsEnabled
        candidate.momentMinimumHours = existing.momentMinimumHours
        candidate.momentMaximumHours = existing.momentMaximumHours
        candidate.nextMomentAt = existing.nextMomentAt
        candidate.updatedAt = existing.updatedAt
        return candidate == existing
    }
}
