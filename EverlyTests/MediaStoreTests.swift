import Foundation
import XCTest
@testable import Everly

final class MediaStoreTests: XCTestCase {
    func testSaveReadUsageAndDelete() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let payload = Data("everly-image".utf8)

        let stored = try await fixture.store.save(payload, kind: .image, fileExtension: "png")
        let loadedPayload = try await fixture.store.data(for: stored.relativePath)
        let imageUsage = try await fixture.store.storageUsage(kind: .image)

        XCTAssertEqual(loadedPayload, payload)
        XCTAssertEqual(imageUsage, Int64(payload.count))

        try await fixture.store.delete(relativePath: stored.relativePath)
        let usageAfterDelete = try await fixture.store.storageUsage(kind: .image)
        XCTAssertEqual(usageAfterDelete, 0)
    }

    func testOrphanCleanupKeepsReferencedFile() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let kept = try await fixture.store.save(Data("keep".utf8), kind: .image, fileExtension: "jpg")
        _ = try await fixture.store.save(Data("remove".utf8), kind: .audio, fileExtension: "m4a")

        try await fixture.store.removeOrphanedFiles(keeping: [kept.relativePath])
        let keptPayload = try await fixture.store.data(for: kept.relativePath)
        let totalUsage = try await fixture.store.storageUsage(kind: nil)

        XCTAssertEqual(keptPayload, Data("keep".utf8))
        XCTAssertEqual(totalUsage, Int64(Data("keep".utf8).count))
    }

    func testOrphanCleanupPreservesCaseAliasAndRemovesUnrelatedFile() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let payload = Data([1, 2])
        let retained = try await fixture.store.save(payload, kind: .image, fileExtension: "png")
        _ = try await fixture.store.save(Data([3]), kind: .image, fileExtension: "png")
        let alias = retained.relativePath.replacingOccurrences(of: ".png", with: ".PNG")
        XCTAssertNotEqual(alias, retained.relativePath)

        try await fixture.store.removeOrphanedFiles(keeping: [alias])

        let stored = try await fixture.store.data(for: retained.relativePath)
        XCTAssertEqual(stored, payload)
        let usage = try await fixture.store.storageUsage(kind: .image)
        XCTAssertEqual(usage, Int64(payload.count))
    }

    func testStagingEquivalentPathsCanCommitOnce() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let stored = try await fixture.store.save(Data([1]), kind: .image, fileExtension: "png")
        let alias = stored.relativePath.replacingOccurrences(of: ".png", with: ".PNG")

        let transaction = try await fixture.store.stageDeletion(relativePaths: [stored.relativePath, alias])
        try await fixture.store.commitDeletion(transaction)

        let usage = try await fixture.store.storageUsage(kind: .image)
        let pending = try await fixture.store.pendingDeletionTransactions()
        XCTAssertEqual(usage, 0)
        XCTAssertTrue(pending.isEmpty)
    }

    func testRejectsPathOutsideMediaRoot() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }

        do {
            _ = try await fixture.store.data(for: "../secret.txt")
            XCTFail("Expected traversal path to be rejected")
        } catch let error as EverlyError {
            XCTAssertEqual(error, .invalidInput("媒体文件路径无效。"))
        }
    }

    func testOrphanCleanupRejectsInvalidReferencedPath() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let kept = try await fixture.store.save(Data("keep".utf8), kind: .image, fileExtension: "png")

        do {
            try await fixture.store.removeOrphanedFiles(keeping: [kept.relativePath, "../outside.png"])
            XCTFail("Expected an invalid media reference to be rejected")
        } catch let error as EverlyError {
            XCTAssertEqual(error, .invalidInput("媒体文件路径无效。"))
        }

        let keptPayload = try await fixture.store.data(for: kept.relativePath)
        XCTAssertEqual(keptPayload, Data("keep".utf8))
    }

    private func makeFixture() throws -> MediaStoreFixture {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyMediaTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        return MediaStoreFixture(
            store: try LocalMediaStore(applicationSupportURL: rootURL),
            rootURL: rootURL
        )
    }
}

private struct MediaStoreFixture {
    let store: LocalMediaStore
    let rootURL: URL

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}
