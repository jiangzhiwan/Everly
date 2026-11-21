import Foundation

struct ChatExcerptDraft: Identifiable, Sendable {
    static let maximumCharacters = 500

    let id: String
    let source: ConversationHistoryFocus
    let sourceVersion: Date
    let author: String
    let text: String
    let destinations: [Destination]

    struct Destination: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        let members: [Member]
    }

    struct Member: Hashable, Sendable {
        let id: String
        let name: String
    }

    func excerpt(from input: String) -> String? {
        Self.validExcerpt(input, in: text)
    }

    static func validExcerpt(_ input: String, in text: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.prefix(maximumCharacters + 1).count <= maximumCharacters,
              text.range(of: trimmed, options: .literal) != nil else { return nil }
        return trimmed
    }
}
