import Foundation

/// Profile DTO synced with the `public.profiles` table.
struct SupabaseProfile: Codable, Sendable, Equatable {
    let id: UUID
    var nickname: String
    var avatarURL: String?
    var preferredAddress: String?
    var interactionPace: String?
    var interests: String?

    enum CodingKeys: String, CodingKey {
        case id, nickname
        case avatarURL = "avatar_url"
        case preferredAddress = "preferred_address"
        case interactionPace = "interaction_pace"
        case interests
    }
}

enum CloudAvatarUpdate: Sendable {
    case unchanged
    case set(String?)
}

protocol SupabaseProfileServicing: Sendable {
    func fetch(userID: UUID, accessToken: String) async throws -> SupabaseProfile?
    func saveIdentity(nickname: String?, avatar: CloudAvatarUpdate, userID: UUID, accessToken: String) async throws -> SupabaseProfile
    func uploadAvatar(_ jpegData: Data, userID: UUID, accessToken: String) async throws -> String
    func downloadAvatar(from url: URL, userID: UUID) async throws -> Data
}

final class SupabaseProfileService: SupabaseProfileServicing {
    private let transport: any SupabaseTransporting

    init(transport: any SupabaseTransporting = SupabaseURLSessionTransport()) {
        self.transport = transport
    }

    private func request(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        accessToken: String,
        contentType: String = "application/json",
        headers: [String: String] = [:],
        body: Data? = nil
    ) async throws -> SupabaseTransportResponse {
        let url = path.hasPrefix("/")
            ? SupabaseConfiguration.projectURL.appendingPathComponent(path)
            : SupabaseConfiguration.restBaseURL.appendingPathComponent(path)
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw SupabaseError.invalidResponse
        }
        if !queryItems.isEmpty { components.queryItems = queryItems }
        guard let requestURL = components.url else { throw SupabaseError.invalidResponse }

        var request = URLRequest(url: requestURL)
        request.httpMethod = method
        request.setValue(SupabaseConfiguration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue(contentType, forHTTPHeaderField: "content-type")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "authorization")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = body
        return try await transport.send(request)
    }

    private func decodeError(_ response: SupabaseTransportResponse) -> SupabaseError {
        let payload = try? JSONDecoder().decode(SupabaseErrorPayload.self, from: response.data)
        return SupabaseError.from(rpcMessage: payload?.message ?? "", status: response.statusCode)
    }

    func fetch(userID: UUID, accessToken: String) async throws -> SupabaseProfile? {
        let result = try await request(
            method: "GET",
            path: "profiles",
            queryItems: [
                URLQueryItem(name: "id", value: "eq.\(userID.uuidString.lowercased())"),
                URLQueryItem(name: "select", value: "id,nickname,avatar_url,preferred_address,interaction_pace,interests")
            ],
            accessToken: accessToken
        )
        guard result.succeeded else { throw decodeError(result) }
        guard let profiles = try? JSONDecoder().decode([SupabaseProfile].self, from: result.data) else {
            throw SupabaseError.invalidResponse
        }
        return profiles.first
    }

    private struct IdentityUpdate: Encodable {
        let nickname: String?
        let id: UUID?
        let avatar: CloudAvatarUpdate

        enum CodingKeys: String, CodingKey {
            case nickname, id
            case avatarURL = "avatar_url"
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(nickname, forKey: .nickname)
            try container.encodeIfPresent(id, forKey: .id)
            // An explicit null clears an existing cloud avatar.
            if case let .set(url) = avatar { try container.encode(url, forKey: .avatarURL) }
        }
    }

    func saveIdentity(nickname: String?, avatar: CloudAvatarUpdate, userID: UUID, accessToken: String) async throws -> SupabaseProfile {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let update = try await request(
            method: "PATCH",
            path: "profiles",
            queryItems: [URLQueryItem(name: "id", value: "eq.\(userID.uuidString.lowercased())")],
            accessToken: accessToken,
            headers: ["Prefer": "return=representation"],
            body: try encoder.encode(IdentityUpdate(nickname: nickname, id: nil, avatar: avatar))
        )
        guard update.succeeded else { throw decodeError(update) }
        if let saved = try decoder.decode([SupabaseProfile].self, from: update.data).first { return saved }

        let insert = try await request(
            method: "POST",
            path: "profiles",
            queryItems: [URLQueryItem(name: "on_conflict", value: "id")],
            accessToken: accessToken,
            headers: ["Prefer": "resolution=ignore-duplicates,return=representation"],
            body: try encoder.encode(IdentityUpdate(
                nickname: nickname ?? "Everly", id: userID, avatar: avatar
            ))
        )
        guard insert.succeeded else { throw decodeError(insert) }
        if let saved = try decoder.decode([SupabaseProfile].self, from: insert.data).first { return saved }
        let retry = try await request(
            method: "PATCH", path: "profiles",
            queryItems: [URLQueryItem(name: "id", value: "eq.\(userID.uuidString.lowercased())")],
            accessToken: accessToken, headers: ["Prefer": "return=representation"],
            body: try encoder.encode(IdentityUpdate(nickname: nickname, id: nil, avatar: avatar))
        )
        guard retry.succeeded else { throw decodeError(retry) }
        guard let saved = try decoder.decode([SupabaseProfile].self, from: retry.data).first else {
            throw SupabaseError.invalidResponse
        }
        return saved
    }

    /// Accept only public avatar objects for the signed-in user on this project's origin.
    static func publicAvatarURL(_ value: String, userID: UUID) -> URL? {
        let prefix = "/storage/v1/object/public/avatars/\(userID.uuidString.lowercased())/"
        guard let url = URL(string: value), url.scheme == "https",
              url.host == SupabaseConfiguration.projectURL.host,
              url.port == nil, url.user == nil, url.password == nil,
              url.path.hasPrefix(prefix), !url.lastPathComponent.isEmpty,
              !url.path.dropFirst(prefix.count).contains("/") else { return nil }
        return url
    }

    func downloadAvatar(from url: URL, userID: UUID) async throws -> Data {
        guard Self.publicAvatarURL(url.absoluteString, userID: userID) == url else {
            throw SupabaseError.invalidResponse
        }
        let result = try await transport.send(URLRequest(url: url))
        guard result.succeeded else { throw decodeError(result) }
        guard !result.data.isEmpty, result.data.count <= 2_000_000 else {
            throw SupabaseError.invalidResponse
        }
        return result.data
    }

    /// Uploads the avatar JPEG to `avatars/<userID>/avatar.jpg` and returns a
    /// cache-busting public URL.
    func uploadAvatar(_ jpegData: Data, userID: UUID, accessToken: String) async throws -> String {
        let objectPath = "\(userID.uuidString.lowercased())/avatar.jpg"
        let result = try await request(
            method: "POST",
            path: "/storage/v1/object/avatars/\(objectPath)",
            accessToken: accessToken,
            contentType: "image/jpeg",
            headers: ["x-upsert": "true"],
            body: jpegData
        )
        guard result.succeeded else { throw decodeError(result) }
        let version = UUID().uuidString.lowercased()
        return SupabaseConfiguration.projectURL
            .appendingPathComponent("storage/v1/object/public/avatars/\(objectPath)")
            .absoluteString + "?v=\(version)"
    }
}
