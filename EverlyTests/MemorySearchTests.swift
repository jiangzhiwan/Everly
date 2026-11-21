import Foundation
import XCTest
@testable import Everly

@MainActor
final class MemorySearchTests: XCTestCase {
    /// Bounded retrieval keeps character isolation: keyword, kind and date
    /// filters only ever see the requested character's memories.
    func testSearchMemoriesFiltersByKeywordKindDateAndLimit() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let now = Date.now

        try fixture.dependencies.memoryRepository.save(makeMemory(
            id: "m-hike", characterID: "character-a", kind: .preference,
            title: "喜欢爬山", detail: "周末常去爬山", updatedAt: now.addingTimeInterval(-100)
        ))
        try fixture.dependencies.memoryRepository.save(makeMemory(
            id: "m-tea", characterID: "character-a", kind: .preference,
            title: "爱喝绿茶", detail: "早晨泡茶", updatedAt: now.addingTimeInterval(-50)
        ))
        try fixture.dependencies.memoryRepository.save(makeMemory(
            id: "m-trip", characterID: "character-a", kind: .event,
            title: "杭州旅行", detail: "一起去了西湖", updatedAt: now.addingTimeInterval(-10)
        ))
        try fixture.dependencies.memoryRepository.save(makeMemory(
            id: "m-other", characterID: "character-b", kind: .event,
            title: "别处的事件", detail: "另一名角色的记忆", updatedAt: now
        ))

        let repository = fixture.dependencies.memoryRepository

        // Keyword matches title or detail inside one character only.
        XCTAssertEqual(
            try repository.searchMemories(characterID: "character-a", keyword: "爬山", kinds: nil, since: nil, limit: 50).map(\.id),
            ["m-hike"]
        )
        XCTAssertEqual(
            try repository.searchMemories(characterID: "character-a", keyword: "西湖", kinds: nil, since: nil, limit: 50).map(\.id),
            ["m-trip"]
        )

        // Kind and recency filters compose; ordering stays newest first.
        XCTAssertEqual(
            try repository.searchMemories(
                characterID: "character-a", keyword: nil,
                kinds: [.preference], since: now.addingTimeInterval(-80), limit: 50
            ).map(\.id),
            ["m-tea"]
        )

        // Limit bounds the result set.
        XCTAssertEqual(
            try repository.searchMemories(characterID: "character-a", keyword: nil, kinds: nil, since: nil, limit: 2).count,
            2
        )
        // Cross-character isolation is structural.
        XCTAssertEqual(
            try repository.searchMemories(characterID: "character-b", keyword: "爬山", kinds: nil, since: nil, limit: 50).count,
            0
        )
    }

    /// Schema V9 metadata round-trips through the repository, and importance
    /// stays clamped to the meaningful 0...3 range.
    func testMemoryMetadataRoundTripsAndClampsImportance() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        var memory = makeMemory(
            id: "m-meta", characterID: "character-a", kind: .event,
            title: "重要承诺", detail: "约好一起看演出", updatedAt: .now
        )
        memory.source = .userEntry
        memory.importance = 3
        memory.visibility = .shareable
        try fixture.dependencies.memoryRepository.save(memory)

        let stored = try fixture.dependencies.memoryRepository.fetchMemories(characterID: "character-a").first { $0.id == "m-meta" }
        XCTAssertEqual(stored?.source, .userEntry)
        XCTAssertEqual(stored?.importance, 3)
        XCTAssertEqual(stored?.visibility, .shareable)

        memory.importance = 99
        try fixture.dependencies.memoryRepository.save(memory)
        let clamped = try fixture.dependencies.memoryRepository.fetchMemories(characterID: "character-a").first { $0.id == "m-meta" }
        XCTAssertEqual(clamped?.importance, 3, "Out-of-range importance must not persist.")
    }

    private func makeMemory(
        id: String, characterID: String, kind: MemoryKind, title: String, detail: String, updatedAt: Date
    ) -> EverlyMemory {
        EverlyMemory(
            id: id,
            characterID: characterID,
            conversationID: "conversation-\(characterID)",
            kind: kind,
            title: title,
            detail: detail,
            occurredAt: nil,
            createdAt: updatedAt,
            updatedAt: updatedAt
        )
    }

    @MainActor
    private struct Fixture {
        let dependencies: AppDependencies
        let rootURL: URL

        init() throws {
            rootURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("EverlyMemorySearchTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
            dependencies = try AppDependencies.inMemory(applicationSupportURL: rootURL)
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: rootURL)
        }
    }
}
