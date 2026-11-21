import Foundation
import XCTest
@testable import Everly

final class BackupRecordMergeTests: XCTestCase {
    private struct Row: Codable, Equatable {
        let id: String
        let name: String
        let created: Date
        let updated: Date
    }

    func testStableIDMergePreservesDuplicateNamesAndEqualTimeConflict() throws {
        let local = [row("edited", "Old", 2), row("equal", "This copy", 3), row("newer", "Newer here", 7)]
        let remote = [row("edited", "New", 4), row("same-name", "New", 2),
                      row("equal", "Other copy", 3), row("newer", "Older there", 5)]
        var first = try merge()
        let result = try first.select(.characters, local: local, incoming: remote,
                                      id: \.id, created: \.created, updated: \.updated)
        XCTAssertEqual(result.final.count, 4)
        XCTAssertEqual(result.upserts.map(\.id), ["edited", "same-name"])
        XCTAssertEqual(result.final.filter { $0.name == "New" }.count, 2)
        XCTAssertEqual(first.report.skipped, [.simultaneousEdits: 1])

        var again = try merge()
        let repeated = try again.select(.characters, local: result.final, incoming: remote,
                                         id: \.id, created: \.created, updated: \.updated)
        XCTAssertEqual(repeated.final, result.final)
        XCTAssertTrue(repeated.upserts.isEmpty)
        XCTAssertEqual(again.report.skipped, first.report.skipped)
    }

    func testTombstoneBlocksOlderBackupAndAllowsLaterRecreation() throws {
        let gone = BackupTombstone(table: .messages, recordID: "gone", deletedAt: date(5))
        let later = row("gone", "Recreated", 9)
        var deletion = try merge(incoming: [gone])
        let deleted = try deletion.select(.messages, local: [row("gone", "Old", 3)], incoming: [],
                                            id: \.id, created: \.created, updated: \.updated)
        XCTAssertTrue(deleted.final.isEmpty)
        XCTAssertEqual(deleted.deletions, ["gone"])
        XCTAssertEqual(deletion.tombstonesToSave, [gone])

        var blocked = try merge(local: deletion.tombstonesToSave)
        let stale = try blocked.select(.messages, local: [], incoming: [row("gone", "Old", 3)],
                                       id: \.id, created: \.created, updated: \.updated)
        XCTAssertTrue(stale.final.isEmpty)
        let restored = try blocked.select(.messages, local: [], incoming: [later],
                                          id: \.id, created: \.created, updated: \.updated)
        XCTAssertEqual(restored.final, [later])
    }

    func testSkipsInvalidClockAndPreservesLockedRole() throws {
        let locked = row("locked", "Original", 3)
        var planner = try merge()
        let result = try planner.select(.characters, local: [locked],
            incoming: [row("locked", "Altered", 8), row("future", "Future", 900), row("backwards", "Invalid", 0)],
            id: \.id, created: \.created, updated: \.updated,
            conflict: { current, candidate in current.name == candidate.name ? nil : .lockedCharacter }
        )
        XCTAssertEqual(result.final, [locked])
        XCTAssertTrue(result.upserts.isEmpty)
        XCTAssertEqual(planner.report.skipped, [.lockedCharacter: 1, .invalidClock: 2])
    }

    private func merge(local: [BackupTombstone] = [], incoming: [BackupTombstone] = []) throws -> BackupRecordMerge {
        try BackupRecordMerge(createdAt: date(10), restoredAt: date(20), local: local, incoming: incoming)
    }

    private func row(_ id: String, _ name: String, _ revision: Int) -> Row {
        Row(id: id, name: name, created: date(1), updated: date(revision))
    }

    private func date(_ seconds: Int) -> Date {
        Date(timeIntervalSinceReferenceDate: TimeInterval(seconds))
    }
}
