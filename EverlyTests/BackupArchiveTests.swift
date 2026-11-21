import Foundation
import XCTest
@testable import Everly

@MainActor
final class BackupArchiveTests: XCTestCase {
    func testSwiftDataSnapshotAndMediaRoundTripWithNoConfigurationSecret() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) } // Temporary test fixture.
        let dependencies = try AppDependencies.inMemory(applicationSupportURL: root)
        let password = "password-fixture"
        let key = "secret-key-fixture"
        let privateBody = "private-memory-fixture"
        let now = Date.now
        let imageBytes = Data(repeating: 73, count: BackupEnvelope.maximumFrameBytes + 11)
        let media = try await dependencies.mediaStore.save(imageBytes, kind: .image, fileExtension: "png")
        var profile = EverlyUserProfile.empty
        profile.avatarPath = media.relativePath
        try dependencies.profileRepository.save(profile)
        try dependencies.modelConfigurationRepository.save(.init(
            capability: .chat, baseURL: "https://example.com/v1", apiKey: key, modelName: "fixture",
            isEnabled: true, followsChatConfiguration: false, updatedAt: now
        ))
        try dependencies.memoryRepository.save(.init(
            id: "memory", characterID: "example", conversationID: nil, kind: .event, title: "fixture",
            detail: privateBody, occurredAt: nil, createdAt: now, updatedAt: now
        ))
        let repository = SwiftDataBackupSnapshotRepository(
            context: dependencies.modelContainer.mainContext,
            display: dependencies.displayPreferencesStore, automation: dependencies.automationPreferencesStore
        )
        let snapshot = try repository.snapshot()
        let archive = BackupArchive(mediaStore: dependencies.mediaStore)
        let url = try await archive.export(snapshot, password: password)
        defer { try? FileManager.default.removeItem(at: url) } // Encrypted test export.
        let verified = try await archive.verify(at: url, password: password)
        XCTAssertEqual(verified.version, BackupManifest.currentVersion)
        XCTAssertEqual(verified.media.map(\.path), [media.relativePath])
        XCTAssertEqual(verified.media.map(\.byteCount), [Int64(imageBytes.count)])
        XCTAssertEqual(verified.business.settings.modelServices.map(\.modelName), ["fixture"])
        XCTAssertEqual(verified.business.relationships.memories.map(\.detail), [privateBody])
        XCTAssertEqual(verified.business.relationships.memories.map(\.visibility), [.internalOnly])

        let packed = try Data(contentsOf: url)
        XCTAssertNil(packed.range(of: Data(privateBody.utf8)))
        XCTAssertNil(packed.range(of: Data(password.utf8)))
        XCTAssertNil(packed.range(of: Data(key.utf8)))

        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() } // Test handle cleanup.
        var reader = try BackupEnvelope.Reader(file: input, password: password)
        _ = try reader.readFrame()
        let manifestBytes = try XCTUnwrap(reader.readFrame())
        let secretExcluded = manifestBytes.range(of: Data(key.utf8)) == nil
            && manifestBytes.range(of: Data(password.utf8)) == nil
            && manifestBytes.range(of: Data("\"apiKey\"".utf8)) == nil
        XCTAssertTrue(secretExcluded)
        XCTAssertNotNil(manifestBytes.range(of: Data(privateBody.utf8)))

        try await dependencies.mediaStore.delete(relativePath: media.relativePath)
        do {
            _ = try await archive.export(snapshot, password: password)
            XCTFail("Export succeeded with missing referenced media")
        } catch let error as EverlyError {
            XCTAssertEqual(error, .mediaFileMissing)
        }
        // The existing archive remains self-contained after the source disappears.
        _ = try await archive.verify(at: url, password: password)
    }

    func testCancelledExportAndStaleShareArtifactsAreRemoved() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) } // Isolated fixture.
        let dependencies = try AppDependencies.inMemory(applicationSupportURL: root)
        let snapshot = try dependencies.backupSnapshotRepository.snapshot()
        let archive = BackupArchive(mediaStore: dependencies.mediaStore, workingDirectory: root)
        let exportDirectory = root.appendingPathComponent("EverlyBackupExports")
        let cancelled = Task {
            try await archive.export(snapshot, password: "fixture-pass") { phase in
                if case .encrypting = phase { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled export returned a file")
        } catch is CancellationError {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: exportDirectory.path), [])
        }
        let shared = try await archive.export(snapshot, password: "fixture-pass")
        await archive.discardExport(shared)
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.path))
        let abandoned = try await archive.export(snapshot, password: "fixture-pass")
        await archive.removeStaleExports(at: .now.addingTimeInterval(2 * 86_400))
        XCTAssertFalse(FileManager.default.fileExists(atPath: abandoned.path))
    }

    func testManifestRejectsMissingMediaPathTraversalAndAliases() throws {
        let container = try EverlyModelContainerFactory.make(isStoredInMemoryOnly: true)
        var profile = EverlyUserProfile.empty
        profile.avatarPath = "Images/Photo.png"
        try SwiftDataProfileRepository(context: container.mainContext).save(profile)
        let repository = SwiftDataBackupSnapshotRepository(
            context: container.mainContext,
            display: TransientDisplayPreferencesStore(), automation: TransientAutomationPreferencesStore()
        )
        let snapshot = try repository.snapshot()
        let path = try XCTUnwrap(profile.avatarPath)
        let digest = Data(repeating: 0xAB, count: 32)
        let valid = BackupManifest.MediaEntry(path: path, byteCount: 1, sha256: digest)
        func make(_ media: [BackupManifest.MediaEntry]) -> BackupManifest {
            BackupManifest(version: BackupManifest.currentVersion, createdAt: .now, business: snapshot, media: media)
        }
        XCTAssertNoThrow(try make([valid]).validateFileList())
        XCTAssertThrowsError(try make([]).validateFileList())
        XCTAssertThrowsError(try make([.init(path: "Images/../Photo.png", byteCount: 1, sha256: digest)]).validateFileList())
        XCTAssertThrowsError(try make([valid, .init(path: "Images/photo.png", byteCount: 1, sha256: digest)]).validateFileList())
    }
}
