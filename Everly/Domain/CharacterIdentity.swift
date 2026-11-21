import Foundation

/// Creative settings fixed when the user confirms the draft.
struct CharacterIdentity: Codable, Hashable, Sendable {
    static let textLimit = 1_000
    static let totalTextLimit = 6_000

    var age: Int?
    var gender = ""
    var occupation = ""
    var appearance = ""
    var voice = ""
    var values = ""
    var behavior = ""
    var emotionalNeeds = ""
    var attachmentStyle = ""
    var backstory = ""
    var interests = ""
    var routine = ""
    var socialRules = ""

    var isAdult: Bool { age.map { $0 >= AdultEligibility.minimumAge } ?? false }

    private static let textFields: [WritableKeyPath<Self, String>] = [
        \.gender, \.occupation, \.appearance, \.voice, \.values, \.behavior, \.emotionalNeeds,
        \.attachmentStyle, \.backstory, \.interests, \.routine, \.socialRules
    ]

    var trimmed: Self {
        var copy = self
        for field in Self.textFields {
            copy[keyPath: field] = copy[keyPath: field].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return copy
    }

    var fitsTextLimits: Bool {
        let lengths = Self.textFields.map { self[keyPath: $0].count }
        return lengths.allSatisfy { $0 <= Self.textLimit } && lengths.reduce(0, +) <= Self.totalTextLimit
    }

    /// A character can use its own core as context. Only public traits belong in shared rosters.
    var promptDescription: String {
        let sections: [(String, String)] = [
            ("Adult age", age.map(String.init) ?? ""), ("Gender", gender), ("Occupation", occupation),
            ("Appearance", appearance), ("Voice description", voice), ("Values", values),
            ("Behavior", behavior), ("Emotional needs", emotionalNeeds), ("Attachment tendencies", attachmentStyle),
            ("Background", backstory), ("Interests", interests), ("Daily routine", routine), ("Social boundaries", socialRules)
        ]
        return sections.compactMap { label, value in value.isEmpty ? nil : "\(label): \(value)" }.joined(separator: "\n")
    }
}

enum CharacterDefinitionError: Error, Equatable, LocalizedError {
    case adultAgeRequired
    case detailsTooLong

    var errorDescription: String? {
        switch self {
        case .adultAgeRequired: AppLocalization.string("请填写不小于 18 岁的角色年龄。")
        case .detailsTooLong: AppLocalization.string("角色设定过长，请缩短后再试。")
        }
    }
}
