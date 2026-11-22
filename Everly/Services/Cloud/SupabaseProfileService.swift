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

protocol SupabaseProfileServicing: Sendable {
    func fetch(userID: UUID, accessToken: String) async throws -> SupabaseProfile?
    func save(_ profile: SupabaseProfile, accessToken: String) async throws -> SupabaseProfile
    func uploadAvatar(_ jpegData: Data, userID: UUID, accessToken: String) async throws -> String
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
        var components = URLComponents(url: path.hasPrefix("/")
            ? SupabaseConfiguration.projectURL.appendingPathComponent(path)
            : SupabaseConfiguration.restBaseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !queryItems.isEmpty { components.queryItems = queryItems }

        var request = URLRequest(url: components.url!)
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

    func save(_ profile: SupabaseProfile, accessToken: String) async throws -> SupabaseProfile {
        let result = try await request(
            method: "POST",
            path: "profiles",
            queryItems: [URLQueryItem(name: "on_conflict", value: "id")],
            accessToken: accessToken,
            headers: ["Prefer": "resolution=merge-duplicates,return=representation"],
            body: try JSONEncoder().encode(profile)
        )
        guard result.succeeded else { throw decodeError(result) }
        guard let saved = try? JSONDecoder().decode([SupabaseProfile].self, from: result.data),
              let first = saved.first else { throw SupabaseError.invalidResponse }
        return first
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
        let version = Int(Date().timeIntervalSince1970)
        return SupabaseConfiguration.projectURL
            .appendingPathComponent("storage/v1/object/public/avatars/\(objectPath)")
            .absoluteString + "?v=\(version)"
    }
}
