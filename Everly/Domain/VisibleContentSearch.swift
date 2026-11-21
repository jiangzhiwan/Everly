import Foundation

enum VisibleContentKind: String, CaseIterable, Hashable, Sendable {
    case text, file, image, audio, keepsake
}

enum VisibleSearchField: String, CaseIterable, Hashable, Sendable {
    case all, person, place, event, mood
}

enum VisibleSearchMode: String, CaseIterable, Hashable, Sendable {
    case keyword, semantic
}

struct VisibleSearchQuery: Hashable, Sendable {
    static let maximumQueryCharacters = 256
    let text: String
    let mode: VisibleSearchMode
    let kind: VisibleContentKind?
    let field: VisibleSearchField
    let day: DateInterval?

    init(
        text: String, mode: VisibleSearchMode = .keyword, kind: VisibleContentKind? = nil,
        field: VisibleSearchField = .all, day: DateInterval? = nil
    ) {
        self.text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumQueryCharacters))
        self.mode = mode
        self.kind = kind
        self.field = field
        self.day = day
    }
}

/// Search references are restricted to content with a user-facing source.
enum VisibleContentID: Hashable, Sendable {
    case message(conversationID: String, messageID: String)
    case attachment(conversationID: String, messageID: String, attachmentID: String)
    case savedMoment(String)
}

struct VisibleContent: Equatable, Identifiable, Sendable {
    let id: VisibleContentID
    let kind: VisibleContentKind
    let title: String
    let author: String
    let text: String
    let city: String?
    let mood: String?
    /// Set only for chat event cards so event search matches their title.
    let eventKind: ChatEvent.Kind?
    let date: Date

    func text(in field: VisibleSearchField) -> String {
        switch field {
        case .all:
            [title, author, text, city ?? "", mood ?? ""].joined(separator: "\n")
        case .person:
            author
        case .place:
            city ?? ""
        case .event:
            kind == .keepsake || eventKind != nil ? text : ""
        case .mood:
            mood ?? ""
        }
    }
}

struct VisibleSearchCursor: Hashable, Sendable {
    struct Position: Hashable, Sendable {
        let date: Date
        let id: String
    }

    enum Stream: Hashable, Sendable {
        case start, after(Position), exhausted
    }

    let messages: Stream
    let bookmarks: Stream

    static let start = Self(messages: .start, bookmarks: .start)
    var hasMore: Bool { messages != .exhausted || bookmarks != .exhausted }
}

struct VisibleSearchBatch: Sendable {
    let content: [VisibleContent]
    let next: VisibleSearchCursor
}

struct VisibleContentVectorUpdate: Sendable {
    let source: VisibleContent
    let payload: Data
}

@MainActor
protocol VisibleContentRepository: AnyObject {
    func candidates(query: VisibleSearchQuery, after cursor: VisibleSearchCursor) throws -> VisibleSearchBatch
    func content(id: VisibleContentID) throws -> VisibleContent?
    func currentContents(_ candidates: [VisibleContent]) throws -> Set<VisibleContentID>
    func vectorPayloads(for contents: [VisibleContent], field: VisibleSearchField) throws -> [VisibleContentID: Data]
    /// Rechecks visibility and source freshness before committing derived entries.
    func saveVectors(_ updates: [VisibleContentVectorUpdate], field: VisibleSearchField) throws
}
