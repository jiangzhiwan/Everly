import Foundation
import XCTest
@testable import Everly

@MainActor
final class UserProfileServiceTests: XCTestCase {
    func testSavingProfileNormalizesFieldsStoresAvatarAndPersistsAllValues() async throws {
        let fixture = try ProfileTestFixture.make()
        defer { fixture.cleanup() }
        let service = UserProfileService(
            repository: fixture.dependencies.profileRepository,
            mediaStore: fixture.dependencies.mediaStore
        )
        var draft = UserProfileDraft(profile: .empty)
        draft.nickname = "  小满  "
        draft.preferredAddress = "  满满  "
        draft.relationshipPace = .proactive
        draft.interests = "  阅读、徒步  "
        draft.avatarData = profilePNGFixture()

        let saved = try await service.save(draft, existingProfile: .empty)

        XCTAssertEqual(saved.nickname, "小满")
        XCTAssertEqual(saved.preferredAddress, "满满")
        XCTAssertEqual(saved.relationshipPace, UserRelationshipPace.proactive.rawValue)
        XCTAssertEqual(saved.interests, "阅读、徒步")
        let avatarPath = try XCTUnwrap(saved.avatarPath)
        let avatarData = try await fixture.dependencies.mediaStore.data(for: avatarPath)
        XCTAssertEqual(avatarData, profilePNGFixture())
        XCTAssertEqual(try fixture.dependencies.profileRepository.fetchProfile(), saved)
    }

    func testReplacingAndRemovingAvatarDeletesOnlyTheCommittedOldFile() async throws {
        let fixture = try ProfileTestFixture.make()
        defer { fixture.cleanup() }
        let repository = fixture.dependencies.profileRepository
        let mediaStore = fixture.dependencies.mediaStore
        let service = UserProfileService(repository: repository, mediaStore: mediaStore)
        let oldFile = try await mediaStore.save(
            profilePNGFixture(),
            kind: .image,
            fileExtension: "png"
        )
        var existing = EverlyUserProfile(
            id: EverlyUserProfile.currentUserID,
            nickname: "旧昵称",
            preferredAddress: "",
            relationshipPace: UserRelationshipPace.natural.rawValue,
            interests: "",
            avatarPath: oldFile.relativePath,
            updatedAt: .now
        )
        try repository.save(existing)
        var replacement = UserProfileDraft(profile: existing)
        replacement.nickname = "新昵称"
        replacement.avatarData = profilePNGFixture()

        existing = try await service.save(replacement, existingProfile: existing)

        let replacementPath = try XCTUnwrap(existing.avatarPath)
        XCTAssertNotEqual(replacementPath, oldFile.relativePath)
        await assertProfileMediaMissing(oldFile.relativePath, store: mediaStore)
        let replacementData = try await mediaStore.data(for: replacementPath)
        XCTAssertEqual(replacementData, profilePNGFixture())

        var removal = UserProfileDraft(profile: existing)
        removal.removesAvatar = true
        let withoutAvatar = try await service.save(removal, existingProfile: existing)

        XCTAssertNil(withoutAvatar.avatarPath)
        await assertProfileMediaMissing(replacementPath, store: mediaStore)
    }

    func testInvalidProfileAndPersistenceFailureDoNotLeaveAvatarFiles() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyProfileFailure-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let mediaStore = try LocalMediaStore(applicationSupportURL: rootURL)
        let repository = FailingProfileRepository()
        let service = UserProfileService(repository: repository, mediaStore: mediaStore)
        var invalid = UserProfileDraft(profile: .empty)
        invalid.nickname = "  "
        invalid.avatarData = profilePNGFixture()

        do {
            _ = try await service.save(invalid, existingProfile: .empty)
            XCTFail("Expected empty nickname to fail")
        } catch {
            XCTAssertEqual(error as? EverlyError, .invalidInput(AppLocalization.string("昵称不能为空。")))
        }
        let usageAfterValidationFailure = try await mediaStore.storageUsage(kind: .image)
        XCTAssertEqual(usageAfterValidationFailure, 0)

        var valid = invalid
        valid.nickname = "小满"
        do {
            _ = try await service.save(valid, existingProfile: .empty)
            XCTFail("Expected repository failure")
        } catch {
            XCTAssertEqual(error as? ProfileRepositoryFailure, .saveFailed)
        }
        let usageAfterPersistenceFailure = try await mediaStore.storageUsage(kind: .image)
        XCTAssertEqual(usageAfterPersistenceFailure, 0)
    }
}

@MainActor
final class ProfileFeatureViewModelTests: XCTestCase {
    func testMediaSettingsApplyImmediatelyAndRestoreWhenViewModelIsRecreated() throws {
        let fixture = try ProfileTestFixture.make()
        defer { fixture.cleanup() }
        let policy = MediaDownloadPolicy()
        let first = makeViewModel(fixture: fixture, policy: policy)
        first.load()
        XCTAssertFalse(policy.allowsCellularDownloads)

        var settings = first.settings
        settings.autoplayVoice = true
        settings.showsTranscription = false
        settings.downloadsOnCellular = true
        settings.updatedAt = .now
        try first.saveSettings(settings)

        XCTAssertEqual(first.settings, settings)
        XCTAssertTrue(policy.allowsCellularDownloads)
        var request = URLRequest(url: URL(string: "https://example.com/media.png") ?? URL(fileURLWithPath: "/"))
        policy.configure(&request)
        XCTAssertTrue(request.allowsCellularAccess)
        XCTAssertTrue(request.allowsExpensiveNetworkAccess)

        let restoredPolicy = MediaDownloadPolicy()
        let restored = makeViewModel(fixture: fixture, policy: restoredPolicy)
        restored.load()

        XCTAssertTrue(restored.settings.autoplayVoice)
        XCTAssertFalse(restored.settings.showsTranscription)
        XCTAssertTrue(restored.settings.downloadsOnCellular)
        XCTAssertTrue(restoredPolicy.allowsCellularDownloads)
    }

    func testProfileSaveUpdatesPresentationAndRestoresAfterViewModelRecreation() async throws {
        let fixture = try ProfileTestFixture.make()
        defer { fixture.cleanup() }
        let first = makeViewModel(fixture: fixture, policy: MediaDownloadPolicy())
        first.load()
        var draft = UserProfileDraft(profile: first.profile)
        draft.nickname = "小满"
        draft.preferredAddress = "满满"
        draft.relationshipPace = .gradual
        draft.interests = "音乐与散步"

        let didSave = await first.saveProfile(draft)
        XCTAssertTrue(didSave)
        XCTAssertEqual(first.currentUser.name, "小满")
        XCTAssertEqual(first.currentUser.status, "音乐与散步")

        let restored = makeViewModel(fixture: fixture, policy: MediaDownloadPolicy())
        restored.load()
        XCTAssertEqual(restored.profile.nickname, "小满")
        XCTAssertEqual(restored.profile.preferredAddress, "满满")
        XCTAssertEqual(restored.profile.relationshipPace, UserRelationshipPace.gradual.rawValue)
        XCTAssertEqual(restored.profile.interests, "音乐与散步")
    }

    private func makeViewModel(
        fixture: ProfileTestFixture,
        policy: any MediaDownloadPolicyManaging
    ) -> ProfileFeatureViewModel {
        ProfileFeatureViewModel(
            repository: fixture.dependencies.profileRepository,
            profileService: fixture.dependencies.userProfileService,
            mediaStore: fixture.dependencies.mediaStore,
            photoLoader: fixture.dependencies.photoLibraryImageLoader,
            mediaDownloadPolicy: policy
        )
    }
}

private struct ProfileTestFixture {
    let dependencies: AppDependencies
    let rootURL: URL

    @MainActor
    static func make() throws -> Self {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("EverlyProfileTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        return ProfileTestFixture(
            dependencies: try AppDependencies.inMemory(applicationSupportURL: rootURL),
            rootURL: rootURL
        )
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}

private enum ProfileRepositoryFailure: Error {
    case saveFailed
}

@MainActor
private final class FailingProfileRepository: ProfileRepository {
    func fetchProfile() throws -> EverlyUserProfile { .empty }
    func save(_ profile: EverlyUserProfile) throws { throw ProfileRepositoryFailure.saveFailed }
    func fetchSettings() throws -> EverlyAppSettings { .defaults }
    func save(_ settings: EverlyAppSettings) throws { throw ProfileRepositoryFailure.saveFailed }
}

private func profilePNGFixture() -> Data {
    Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=") ?? Data()
}

private func assertProfileMediaMissing(
    _ path: String,
    store: any MediaStoring,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await store.data(for: path)
        XCTFail("Expected media file to be missing", file: file, line: line)
    } catch {
        XCTAssertEqual(error as? EverlyError, .mediaFileMissing, file: file, line: line)
    }
}
