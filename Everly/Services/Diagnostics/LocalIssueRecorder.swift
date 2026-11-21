import Foundation

actor LocalIssueRecorder {
    enum Category: String, Codable, CaseIterable, Identifiable, Sendable {
        case interaction, privacy, service

        var id: Self { self }

        var title: String {
            switch self {
            case .interaction: AppLocalization.string("互动内容")
            case .privacy: AppLocalization.string("隐私与权限")
            case .service: AppLocalization.string("模型与功能")
            }
        }
    }

    struct Entry: Codable, Sendable, Identifiable {
        let id: UUID
        let category: Category
        let date: Date
    }

    private static let maximumEntries = 50
    private static let maximumBytes = 32_768
    private let url: URL?
    private var volatile: [Entry] = []

    init(directory: URL? = nil) {
        url = directory?.appendingPathComponent("LocalIssues.json")
    }

    func entries() throws -> [Entry] {
        guard let url else { return volatile }
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let handle = try FileHandle(forReadingFrom: url)
        defer { handle.closeFile() }
        guard let data = try handle.read(upToCount: Self.maximumBytes + 1),
              data.count <= Self.maximumBytes else { throw EverlyError.persistenceFailed }
        return try JSONDecoder().decode([Entry].self, from: data)
    }

    func record(_ category: Category) throws -> [Entry] {
        try Task.checkCancellation()
        let values = Array(([Entry(id: UUID(), category: category, date: .now)] + (try entries())).prefix(Self.maximumEntries))
        if let url {
            try JSONEncoder().encode(values).write(to: url, options: [.atomic, .completeFileProtection])
        } else {
            volatile = values
        }
        return values
    }

    func clear() throws {
        if let url, FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        volatile = []
    }
}
