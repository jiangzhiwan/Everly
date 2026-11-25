import UIKit
import XCTest
@testable import Everly

final class CloudAvatarSyncTests: XCTestCase {
    @MainActor
    func testAvatarReplacementRetryRefreshAndRemoval() async throws {
        let transport = AvatarSyncTransport()
        let store = AccountSessionStore(
            authService: SupabaseAuthService(transport: transport),
            profileService: SupabaseProfileService(transport: transport),
            accountService: SupabaseAccountService(transport: transport),
            credentials: CloudCredentialStore(service: "com.everly.avatar-tests." + UUID().uuidString)
        )
        defer { store.logout() }

        await store.login(.email("avatar@example.com"), password: "fixture-password")
        await store.refreshAccountData()
        let oldURL = try XCTUnwrap(store.avatarURL)

        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let png = try XCTUnwrap(image.pngData())
        await store.syncAvatar(.replacement(png), nickname: "New nickname")
        XCTAssertNotNil(store.avatarSyncMessage)
        guard case .replacement(let preview) = store.avatarPreview else {
            return XCTFail("A failed upload should keep the pending avatar available for retry")
        }
        XCTAssertEqual(preview, png)

        await store.retryAvatarSync()
        XCTAssertNil(store.avatarSyncMessage)
        let newURL = try XCTUnwrap(store.avatarURL)
        XCTAssertNotEqual(oldURL, newURL)
        XCTAssertEqual(store.cloudProfile?.nickname, "Existing cloud nickname")

        await store.refreshAccountData()
        XCTAssertEqual(store.avatarURL, newURL)
        let jpegWasUploaded = await transport.jpegWasUploaded
        XCTAssertTrue(jpegWasUploaded)

        await store.syncAvatar(.removal, nickname: "New nickname")
        await store.refreshAccountData()
        XCTAssertNil(store.avatarURL)
        let removalWasExplicitNull = await transport.removalWasExplicitNull
        XCTAssertTrue(removalWasExplicitNull)
    }

    @MainActor
    func testNicknameOnlySyncPreservesAvatarAndIsVisibleInANewSession() async throws {
        let transport = AvatarSyncTransport()
        func makeStore() -> AccountSessionStore {
            AccountSessionStore(
                authService: SupabaseAuthService(transport: transport),
                profileService: SupabaseProfileService(transport: transport),
                accountService: SupabaseAccountService(transport: transport),
                credentials: CloudCredentialStore(service: "com.everly.identity-tests." + UUID().uuidString)
            )
        }
        let first = makeStore()
        let second = makeStore()
        defer { first.logout(); second.logout() }
        await first.login(.email("avatar@example.com"), password: "fixture-password")
        await first.refreshAccountData()
        let avatar = try XCTUnwrap(first.avatarURL)
        let saved = await first.syncIdentity(nickname: "New nickname", avatar: nil)
        XCTAssertTrue(saved)
        await second.login(.email("avatar@example.com"), password: "fixture-password")
        await second.refreshAccountData()
        XCTAssertEqual(second.cloudNickname, "New nickname")
        XCTAssertEqual(second.avatarURL, avatar)
        await second.loadCloudAvatar()
        XCTAssertNotNil(second.visibleCloudAvatarData.flatMap { UIImage(data: $0) })
    }

    func testPublicAvatarURLsAreRestrictedToTheUsersStorageFolder() throws {
        let id = try XCTUnwrap(UUID(uuidString: "684CB7CE-81C7-4876-9B35-E713626351E9"))
        let path = "storage/v1/object/public/avatars/\(id.uuidString.lowercased())/avatar.jpg"
        let expected = SupabaseConfiguration.projectURL.appendingPathComponent(path)
        XCTAssertEqual(SupabaseProfileService.publicAvatarURL(expected.absoluteString, userID: id), expected)
        XCTAssertNil(SupabaseProfileService.publicAvatarURL(expected.absoluteString, userID: UUID()))
        XCTAssertNil(SupabaseProfileService.publicAvatarURL("https://example.com/" + path, userID: id))
    }
}

private actor AvatarSyncTransport: SupabaseTransporting {
    private static let userID = "684CB7CE-81C7-4876-9B35-E713626351E9"
    private var avatarURL: String? = SupabaseConfiguration.projectURL
        .appendingPathComponent("storage/v1/object/public/avatars/\(userID.lowercased())/avatar.jpg")
        .absoluteString
    private var nickname = "Existing cloud nickname"
    private var rejectsNextUpload = true
    private(set) var jpegWasUploaded = false
    private(set) var removalWasExplicitNull = false

    func send(_ request: URLRequest) async throws -> SupabaseTransportResponse {
        switch request.url?.lastPathComponent {
        case "token":
            let payload = """
            {"access_token":"fixture-access","refresh_token":"fixture-refresh","user":{"id":"\(Self.userID)","email":"avatar@example.com"}}
            """
            return SupabaseTransportResponse(data: Data(payload.utf8), statusCode: 200)
        case "avatar.jpg":
            if request.httpMethod == "GET" {
                let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
                    UIColor.systemPink.setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
                }
                return SupabaseTransportResponse(data: try XCTUnwrap(image.jpegData(compressionQuality: 0.8)), statusCode: 200)
            }
            if rejectsNextUpload {
                rejectsNextUpload = false
                return SupabaseTransportResponse(data: Data(), statusCode: 503)
            }
            jpegWasUploaded = request.value(forHTTPHeaderField: "content-type") == "image/jpeg"
                && request.httpBody?.prefix(2) == Data([0xFF, 0xD8])
            return SupabaseTransportResponse(data: Data(), statusCode: 200)
        case "profiles":
            if request.httpMethod == "PATCH" {
                let body = try XCTUnwrap(request.httpBody)
                let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                if let nickname = fields["nickname"] as? String { self.nickname = nickname }
                if let avatar = fields["avatar_url"] {
                    avatarURL = avatar as? String
                    removalWasExplicitNull = avatar is NSNull
                }
            }
            let id = try XCTUnwrap(UUID(uuidString: Self.userID))
            let profile = SupabaseProfile(id: id, nickname: nickname, avatarURL: avatarURL)
            return SupabaseTransportResponse(data: try JSONEncoder().encode([profile]), statusCode: 200)
        case "logout":
            return SupabaseTransportResponse(data: Data(), statusCode: 200)
        default:
            return SupabaseTransportResponse(data: Data(), statusCode: 503)
        }
    }
}
