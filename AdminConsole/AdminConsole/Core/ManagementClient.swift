import Foundation

/// HTTP client for the Supabase Management API, authenticated with a personal
/// access token (PAT). Covers arbitrary SQL execution, edge function listing,
/// platform logs and Auth global configuration.
struct ManagementClient {
    static let apiBase = URL(string: "https://api.supabase.com")!

    let token: String
    let projectRef: String

    private var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 600
        return URLSession(configuration: configuration)
    }

    // MARK: Core request

    struct Response {
        let data: Data
        let status: Int

        var ok: Bool { (200..<300).contains(status) }
        var text: String { String(data: data, encoding: .utf8) ?? "" }

        var jsonValue: JSONValue? {
            (try? JSONDecoder().decode(JSONValue.self, from: data))
        }
    }

    func request(_ method: String, path: String, body: JSONValue? = nil) async throws -> Response {
        guard let url = URL(string: Self.apiBase.absoluteString + path) else {
            throw OpError("无效的请求地址", path)
        }
        var httpRequest = URLRequest(url: url)
        httpRequest.httpMethod = method
        httpRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        httpRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            httpRequest.httpBody = try encoder.encode(body)
        }

        do {
            let (data, urlResponse) = try await session.data(for: httpRequest)
            let status = (urlResponse as? HTTPURLResponse)?.statusCode ?? 0
            return Response(data: data, status: status)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw OpError("网络请求失败", error.localizedDescription)
        }
    }

    // MARK: SQL execution

    /// Execute SQL via `POST /v1/projects/{ref}/database/query`.
    /// Returns the rows as generic JSON values (empty array for no results).
    func executeSQL(_ sql: String) async throws -> [JSONValue] {
        let response = try await request(
            "POST", path: "/v1/projects/\(projectRef)/database/query",
            body: .object(["query": .string(sql)]))
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "执行 SQL")
        }
        if case .array(let rows) = response.jsonValue { return rows }
        if case .object(let dict) = response.jsonValue,
           let message = dict["message"]?.stringValue, !message.isEmpty {
            throw OpError("SQL 执行错误", message)
        }
        return []
    }

    /// Execute SQL and return the single scalar of the first row, if any.
    func executeScalarSQL(_ sql: String) async throws -> JSONValue? {
        let rows = try await executeSQL(sql)
        guard let first = rows.first, case .object(let dict) = first else { return nil }
        return dict.values.first
    }

    // MARK: Edge functions

    struct EdgeFunctionInfo: Identifiable, Hashable {
        var id: String { slug }
        let slug: String
        let name: String?
        let status: String?
        let verifyJWT: Bool?
        let createdAt: String?
        let updatedAt: String?
    }

    func listFunctions() async throws -> [EdgeFunctionInfo] {
        let response = try await request("GET", path: "/v1/projects/\(projectRef)/functions")
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "获取函数列表")
        }
        guard let payload = response.jsonValue, case .array(let items) = payload else { return [] }
        return items.map { item in
            EdgeFunctionInfo(
                slug: item["slug"]?.stringValue ?? "?",
                name: item["name"]?.stringValue,
                status: item["status"]?.stringValue,
                verifyJWT: item["verify_jwt"]?.boolValue,
                createdAt: item["created_at"]?.stringValue,
                updatedAt: item["updated_at"]?.stringValue)
        }
    }

    // MARK: Logs (analytics endpoints / logs.all)

    struct LogRow: Identifiable {
        let timestampText: String
        let message: String
        let detail: String
        var id: String { "\(timestampText)-\(message.hashValue)" }
    }

    private static let logSources = [
        "edge_logs", "api_logs", "db_logs", "auth_logs", "storage_logs",
    ]

    /// Query platform logs through the logflare-style `logs.all` endpoint.
    func fetchLogs(source: String, hours: Int, limit: Int) async throws -> [LogRow] {
        precondition(Self.logSources.contains(source), "unknown log source \(source)")
        let sql = """
        select
          cast(t.timestamp as text) as ts,
          t.event_message,
          t.metadata
        from \(source) t
        where t.timestamp > now() - interval '\(hours) hours'
        order by t.timestamp desc
        limit \(limit)
        """
        let response = try await request(
            "POST", path: "/v1/projects/\(projectRef)/analytics/endpoints/logs.all",
            body: .object(["sql": .string(sql)]))
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "获取日志")
        }
        guard let payload = response.jsonValue,
              case .array(let items) = payload else { return [] }

        return items.map { item in
            let metadata = item["metadata"]?.prettyJSON ?? ""
            return LogRow(
                timestampText: Format.rawTimestamp(item["ts"]?.stringValue ?? item["timestamp"]?.stringValue),
                message: item["event_message"]?.stringValue ?? item.cellText,
                detail: metadata)
        }
    }

    // MARK: Auth config

    func fetchAuthConfig() async throws -> JSONValue {
        let response = try await request("GET", path: "/v1/projects/\(projectRef)/config/auth")
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "获取 Auth 配置")
        }
        guard let payload = response.jsonValue else {
            throw OpError("获取 Auth 配置失败", "响应不是合法 JSON")
        }
        return payload
    }

    /// Merge a partial JSON patch into the Auth global config.
    func updateAuthConfig(patch: JSONValue) async throws {
        guard case .object(let dict) = patch, !dict.isEmpty else {
            throw OpError("无效的补丁", "需要 JSON 对象")
        }
        let response = try await request(
            "PATCH", path: "/v1/projects/\(projectRef)/config/auth", body: patch)
        guard response.ok else {
            throw OpError.http(status: response.status, body: response.text, context: "更新 Auth 配置")
        }
    }
}

// MARK: - Timestamp helpers for logs

extension Format {
    /// Logflare timestamps come back as epoch microseconds-as-text.
    static func rawTimestamp(_ raw: String?) -> String {
        guard let raw, let value = Double(raw), value > 0 else { return raw ?? "—" }
        // Heuristic: microseconds epoch (>1e15) vs seconds.
        let seconds = value > 1e15 ? value / 1_000_000 : value
        let date = Date(timeIntervalSince1970: seconds)
        return date.formatted(date: .abbreviated, time: .standard)
    }
}
