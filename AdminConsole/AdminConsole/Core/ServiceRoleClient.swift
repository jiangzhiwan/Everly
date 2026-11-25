import Foundation

/// HTTP client authenticated with the project's service-role key. Used for
/// Auth Admin API, Storage and Edge Function invocation. Never leave this Mac.
struct ServiceRoleClient {
    let baseURL: URL
    let serviceKey: String

    private var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 300
        return URLSession(configuration: configuration)
    }

    // MARK: Core request

    struct Response {
        let data: Data
        let status: Int

        var ok: Bool { (200..<300).contains(status) }

        var text: String { String(data: data, encoding: .utf8) ?? "" }
    }

    func request(
        _ method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        contentType: String = "application/json",
        prefer: String? = nil
    ) async throws -> Response {
        guard var components = URLComponents(
            url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        else { throw OpError("无效的请求地址", path) }
        if !query.isEmpty { components.queryItems = query }

        guard let url = components.url else { throw OpError("无效的请求地址", path) }

        var httpRequest = URLRequest(url: url)
        httpRequest.httpMethod = method
        httpRequest.httpBody = body
        httpRequest.setValue(serviceKey, forHTTPHeaderField: "apikey")
        httpRequest.setValue("Bearer \(serviceKey)", forHTTPHeaderField: "Authorization")
        httpRequest.setValue(contentType, forHTTPHeaderField: "Content-Type")
        if let prefer { httpRequest.setValue(prefer, forHTTPHeaderField: "Prefer") }

        do {
            let (data, urlResponse) = try await session.data(for: httpRequest)
            let status = (urlResponse as? HTTPURLResponse)?.statusCode ?? 0
            return Response(data: data, status: status)
        } catch let error as URLError where error.code == .cancelled {
            // View/task cancellation is benign — surface as CancellationError
            // so the UI can ignore it instead of alerting.
            throw CancellationError()
        } catch let error as URLError {
            throw OpError("网络请求失败", error.localizedDescription)
        }
    }

    private func jsonBody(_ value: JSONValue) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    // MARK: Auth Admin

    struct AdminUser: Codable, Identifiable, Hashable {
        let id: String
        let email: String?
        let phone: String?
        let emailConfirmedAt: String?
        let phoneConfirmedAt: String?
        let bannedUntil: String?
        let confirmationSentAt: String?
        let createdAt: String?
        let lastSignInAt: String?
        let isAnonymous: Bool?

        enum CodingKeys: String, CodingKey {
            case id, email, phone
            case emailConfirmedAt = "email_confirmed_at"
            case phoneConfirmedAt = "phone_confirmed_at"
            case bannedUntil = "banned_until"
            case confirmationSentAt = "confirmation_sent_at"
            case createdAt = "created_at"
            case lastSignInAt = "last_sign_in_at"
            case isAnonymous = "is_anonymous"
        }

        var isBanned: Bool {
            guard let bannedUntil, !bannedUntil.isEmpty else { return false }
            return true
        }

        var isEmailConfirmed: Bool { emailConfirmedAt != nil }
    }

    func listUsers(page: Int, perPage: Int = 50) async throws -> (users: [AdminUser], total: Int?) {
        let response = try await request(
            "GET", path: "auth/v1/admin/users",
            query: [
                URLQueryItem(name: "page", value: String(page)),
                URLQueryItem(name: "per_page", value: String(perPage)),
            ])
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "获取用户列表")
        }
        // GoTrue returns either {"users": [...], ...} (newer) or a bare array
        // (older builds). Accept both shapes.
        let decoder = JSONDecoder()
        struct Page: Decodable { let users: [AdminUser] }
        if let page = try? decoder.decode(Page.self, from: response.data) {
            let total = (try? decoder.decode(TotalHint.self, from: response.data))?.total
            return (page.users, total)
        }
        let users = try decoder.decode([AdminUser].self, from: response.data)
        return (users, nil)
    }

    private struct TotalHint: Decodable {
        let total: Int?
    }

    func updateUser(_ userId: String, payload: JSONValue) async throws {
        let response = try await request(
            "PUT", path: "auth/v1/admin/users/\(userId)",
            body: try jsonBody(payload))
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "更新用户")
        }
    }

    func deleteUser(_ userId: String) async throws {
        let response = try await request("DELETE", path: "auth/v1/admin/users/\(userId)")
        guard response.ok || response.status == 404 else {
            throw OpError.http(status: response.status, body: response.text, context: "删除用户")
        }
    }

    /// Ask GoTrue for an admin link (recover / invite / magiclink etc.) and
    /// return the action link for copy-out.
    func generateLink(type: String, email: String) async throws -> String {
        let response = try await request(
            "POST", path: "auth/v1/admin/generate_link",
            body: try jsonBody(.object(["type": .string(type), "email": .string(email)])))
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "生成链接")
        }
        guard let payload = try? JSONDecoder().decode(JSONValue.self, from: response.data),
              let link = payload["action_link"]?.stringValue, !link.isEmpty
        else { throw OpError("生成链接失败", "响应中没有 action_link：\(response.text)") }
        return link
    }

    struct SessionRow: Codable, Identifiable {
        let id: String
        let createdAt: String?
        let updatedAt: String?
        let userAgent: String?
        let ip: String?

        enum CodingKeys: String, CodingKey {
            case id
            case createdAt = "created_at"
            case updatedAt = "updated_at"
            case userAgent = "user_agent"
            case ip
        }
    }

    func listSessions(userId: String) async throws -> [SessionRow] {
        let response = try await request("GET", path: "auth/v1/admin/users/\(userId)/sessions")
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "获取会话")
        }
        return (try? JSONDecoder().decode([SessionRow].self, from: response.data)) ?? []
    }

    func revokeAllSessions(userId: String) async throws {
        let response = try await request("DELETE", path: "auth/v1/admin/users/\(userId)/sessions")
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "吊销全部会话")
        }
    }

    func revokeSession(userId: String, sessionId: String) async throws {
        let response = try await request(
            "DELETE", path: "auth/v1/admin/users/\(userId)/sessions/\(sessionId)")
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "吊销会话")
        }
    }

    // MARK: Edge Function invocation

    func invokeFunction(slug: String, body: JSONValue) async throws -> (status: Int, text: String) {
        let response = try await request(
            "POST", path: "functions/v1/\(slug)",
            body: try jsonBody(body))
        return (response.status, response.text)
    }

    // MARK: Storage

    struct Bucket: Codable, Identifiable, Hashable {
        let id: String
        let name: String
        let isPublic: Bool?
        let createdAt: String?

        enum CodingKeys: String, CodingKey {
            case id, name
            case isPublic = "public"
            case createdAt = "created_at"
        }
    }

    func listBuckets() async throws -> [Bucket] {
        let response = try await request("GET", path: "storage/v1/bucket")
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "获取 bucket 列表")
        }
        return (try? JSONDecoder().decode([Bucket].self, from: response.data)) ?? []
    }

    func createBucket(name: String, isPublic: Bool) async throws {
        let response = try await request(
            "POST", path: "storage/v1/bucket",
            body: try jsonBody(.object(["name": .string(name), "public": .bool(isPublic)])))
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "创建 bucket")
        }
    }

    func deleteBucket(name: String) async throws {
        let response = try await request("DELETE", path: "storage/v1/bucket/\(name)")
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "删除 bucket")
        }
    }

    struct StorageObject: Codable, Identifiable {
        let name: String
        let id: String?
        let updatedAt: String?
        let metadata: ObjectMetadata?

        struct ObjectMetadata: Codable {
            let size: Int?
            let mimeType: String?

            enum CodingKeys: String, CodingKey {
                case size
                case mimeType = "mimetype"
            }
        }

        var id1: String { id ?? name }
        var isFolder: Bool { id == nil }
    }

    func listObjects(bucket: String, prefix: String, limit: Int = 200) async throws -> [StorageObject] {
        let body: JSONValue = .object([
            "prefix": .string(prefix),
            "limit": .int(limit),
            "offset": .int(0),
            "sortBy": .object(["column": .string("name"), "order": .string("asc")]),
        ])
        let response = try await request(
            "POST", path: "storage/v1/object/list/\(bucket)", body: try jsonBody(body))
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "列出对象")
        }
        return (try? JSONDecoder().decode([StorageObject].self, from: response.data)) ?? []
    }

    func uploadObject(bucket: String, path: String, data: Data, mimeType: String) async throws {
        let encodedPath = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        let response = try await request(
            "POST", path: "storage/v1/object/\(bucket)/\(encodedPath)",
            body: data, contentType: mimeType)
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "上传对象")
        }
    }

    func downloadObject(bucket: String, path: String) async throws -> Data {
        let encodedPath = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        let response = try await request("GET", path: "storage/v1/object/\(bucket)/\(encodedPath)")
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "下载对象")
        }
        return response.data
    }

    func deleteObject(bucket: String, path: String) async throws {
        let encodedPath = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        let response = try await request(
            "DELETE", path: "storage/v1/object/\(bucket)/\(encodedPath)",
            body: Data("{}".utf8))
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "删除对象")
        }
    }
}
