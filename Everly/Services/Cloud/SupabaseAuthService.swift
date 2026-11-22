import Foundation

/// Auth DTOs mirroring the GoTrue API payloads.

struct SupabaseAuthIdentity: Decodable, Sendable {
    let provider: String?
}

struct SupabaseAuthUser: Decodable, Sendable {
    let id: UUID
    let email: String?

    init(id: UUID, email: String?) {
        self.id = id
        self.email = email
    }

    enum CodingKeys: String, CodingKey {
        case id, email
    }
}

struct SupabaseAuthSession: Decodable, Sendable {
    let accessToken: String
    let refreshToken: String
    let user: SupabaseAuthUser
    let expiresIn: Int?
    let expiresAtUnix: Int?
    let expiresAt: Date

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case user
        case expiresIn = "expires_in"
        case expiresAtUnix = "expires_at"
    }

    init(accessToken: String, refreshToken: String, user: SupabaseAuthUser, expiresIn: Int? = nil, expiresAtUnix: Int? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.user = user
        self.expiresIn = expiresIn
        self.expiresAtUnix = expiresAtUnix
        self.expiresAt = Self.expirationDate(accessToken: accessToken, expiresIn: expiresIn, expiresAtUnix: expiresAtUnix)
            ?? Date(timeIntervalSinceNow: Self.defaultValidity)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            accessToken: container.decode(String.self, forKey: .accessToken),
            refreshToken: container.decode(String.self, forKey: .refreshToken),
            user: container.decode(SupabaseAuthUser.self, forKey: .user),
            expiresIn: container.decodeIfPresent(Int.self, forKey: .expiresIn),
            expiresAtUnix: container.decodeIfPresent(Int.self, forKey: .expiresAtUnix)
        )
    }

    static let defaultValidity: TimeInterval = 3_600

    static func expirationDate(
        accessToken: String,
        expiresIn: Int? = nil,
        expiresAtUnix: Int? = nil,
        now: Date = .now
    ) -> Date? {
        if let jwtExpiration = jwtExpiration(from: accessToken) { return jwtExpiration }
        if let expiresAtUnix { return Date(timeIntervalSince1970: TimeInterval(expiresAtUnix)) }
        if let expiresIn { return now.addingTimeInterval(TimeInterval(expiresIn)) }
        return nil
    }

    /// Reads `exp` from a JWT without any third-party dependency.
    static func jwtExpiration(from accessToken: String) -> Date? {
        let pieces = accessToken.split(separator: ".")
        guard pieces.count > 1 else { return nil }
        var payload = String(pieces[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let expiration = (object["exp"] as? NSNumber)?.doubleValue else { return nil }
        return Date(timeIntervalSince1970: expiration)
    }

    var isExpiring: Bool {
        expiresAt.timeIntervalSinceNow < Self.refreshLeadInterval
    }

    static let refreshLeadInterval: TimeInterval = 120
}

/// Signup returns either a full session (auto-confirm on) or, when email
/// confirmation is pending, a bare user object with no tokens. Both shapes
/// decode; `session` is nil only in the confirmation-pending case.
struct SupabaseSignUpResponse: Decodable, Sendable {
    let accessToken: String?
    let refreshToken: String?
    let user: SupabaseAuthUser?
    let expiresIn: Int?
    let expiresAtUnix: Int?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case user
        case id
        case email
        case expiresIn = "expires_in"
        case expiresAtUnix = "expires_at"
    }

    init(accessToken: String?, refreshToken: String?, user: SupabaseAuthUser?) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.user = user
        self.expiresIn = nil
        self.expiresAtUnix = nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try container.decodeIfPresent(String.self, forKey: .accessToken)
        refreshToken = try container.decodeIfPresent(String.self, forKey: .refreshToken)
        expiresIn = try container.decodeIfPresent(Int.self, forKey: .expiresIn)
        expiresAtUnix = try container.decodeIfPresent(Int.self, forKey: .expiresAtUnix)
        if let nested = try? container.decode(SupabaseAuthUser.self, forKey: .user) {
            user = nested
        } else if let flatID = try? container.decode(UUID.self, forKey: .id) {
            // Pending-confirmation response: the user fields sit at the top
            // level with no session and no nested `user` key.
            let flatEmail = try? container.decodeIfPresent(String.self, forKey: .email)
            user = SupabaseAuthUser(id: flatID, email: flatEmail)
        } else {
            user = nil
        }
    }

    var session: SupabaseAuthSession? {
        guard let accessToken, let refreshToken, let user else { return nil }
        return SupabaseAuthSession(
            accessToken: accessToken, refreshToken: refreshToken, user: user, expiresIn: expiresIn, expiresAtUnix: expiresAtUnix
        )
    }
}

enum PasswordLoginIdentifier: Equatable {
    case email(String)
    case uid(String)

    init?(_ input: String) {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = value.utf8
        if digits.count == 7, let first = digits.first, first >= 49, first <= 57,
           digits.allSatisfy({ (48...57).contains($0) }) {
            self = .uid(value)
        } else {
            let parts = value.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }),
                  !value.contains(where: \.isWhitespace) else { return nil }
            self = .email(value.lowercased())
        }
    }
}

/// Every auth call the login layer depends on. `SupabaseAuthService` is the
/// live implementation; tests inject a mock.
protocol SupabaseAuthServicing: Sendable {
    func login(email: String, password: String) async throws -> SupabaseAuthSession
    func login(uid: String, password: String) async throws -> SupabaseAuthSession
    func loginWithOTP(email: String, code: String) async throws -> SupabaseAuthSession
    func sendOTP(email: String) async throws
    func register(email: String, password: String) async throws -> SupabaseSignUpResponse
    func verifyRegistration(email: String, code: String) async throws -> SupabaseAuthSession
    func resendRegistrationEmail(email: String) async throws
    func requestPasswordReset(email: String) async throws
    func resetPassword(email: String, code: String, password: String) async throws -> SupabaseAuthSession
    func refresh(refreshToken: String) async throws -> SupabaseAuthSession
    func logout(accessToken: String) async
}

final class SupabaseAuthService: SupabaseAuthServicing {
    private let transport: any SupabaseTransporting

    init(transport: any SupabaseTransporting = SupabaseURLSessionTransport()) {
        self.transport = transport
    }

    // MARK: - Requests

    private func request(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        accessToken: String? = nil,
        body: Data? = nil
    ) async throws -> SupabaseTransportResponse {
        var components = URLComponents(
            url: SupabaseConfiguration.authBaseURL.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        )!
        if !queryItems.isEmpty { components.queryItems = queryItems }

        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue(SupabaseConfiguration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let accessToken {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "authorization")
        }
        request.httpBody = body
        return try await transport.send(request)
    }

    private func decodeError(_ response: SupabaseTransportResponse) -> SupabaseError {
        let payload = try? JSONDecoder().decode(SupabaseErrorPayload.self, from: response.data)
        return SupabaseError.from(
            authMessage: payload?.message ?? "",
            status: response.statusCode,
            errorCode: payload?.code
        )
    }

    private static func normalizeEmail(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func emailData(_ email: String, createUser: Bool? = nil) throws -> Data {
        let normalized = normalizeEmail(email)
        guard normalized.contains("@"), !normalized.hasSuffix("@"), !normalized.hasPrefix("@") else {
            throw SupabaseError.invalidResponse
        }
        var body: [String: Any] = ["email": normalized]
        if let createUser { body["create_user"] = createUser }
        return try JSONSerialization.data(withJSONObject: body)
    }

    // MARK: - SupabaseAuthServicing

    func login(email: String, password: String) async throws -> SupabaseAuthSession {
        let result = try await request(
            method: "POST",
            path: "token",
            queryItems: [URLQueryItem(name: "grant_type", value: "password")],
            body: try JSONSerialization.data(withJSONObject: ["email": Self.normalizeEmail(email), "password": password])
        )
        guard result.succeeded else { throw decodeError(result) }
        return try decodeSession(result.data)
    }

    func login(uid: String, password: String) async throws -> SupabaseAuthSession {
        var request = URLRequest(url: SupabaseConfiguration.functionURL("uid-login"))
        request.httpMethod = "POST"
        request.setValue(SupabaseConfiguration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["uid": uid, "password": password])
        let result = try await transport.send(request)
        guard result.succeeded else { throw decodeError(result) }
        return try decodeSession(result.data)
    }

    /// Exchanges a 6-digit email OTP for a session through the `/verify`
    /// endpoint. GoTrue's `/token` handler accepts only password, refresh
    /// token, id_token, pkce and web3 grants — there is no `otp` grant, so a
    /// `token?grant_type=otp` call is rejected as unsupported.
    func loginWithOTP(email: String, code: String) async throws -> SupabaseAuthSession {
        try await verifyCode(email: email, code: code, type: "email")
    }

    private func verifyCode(email: String, code: String, type: String) async throws -> SupabaseAuthSession {
        let result = try await request(
            method: "POST",
            path: "verify",
            body: try JSONSerialization.data(withJSONObject: [
                "type": type, "email": Self.normalizeEmail(email), "token": code
            ])
        )
        guard result.succeeded else { throw decodeError(result) }
        return try decodeSession(result.data)
    }

    func sendOTP(email: String) async throws {
        let result = try await request(
            method: "POST",
            path: "otp",
            body: try Self.emailData(email, createUser: false)
        )
        guard result.succeeded else { throw decodeError(result) }
    }

    func register(email: String, password: String) async throws -> SupabaseSignUpResponse {
        let result = try await request(
            method: "POST",
            path: "signup",
            body: try JSONSerialization.data(withJSONObject: [
                "email": Self.normalizeEmail(email), "password": password
            ])
        )
        guard result.succeeded else { throw decodeError(result) }
        do {
            let signup = try JSONDecoder().decode(SupabaseSignUpResponse.self, from: result.data)
            guard signup.user != nil,
                  (signup.accessToken == nil) == (signup.refreshToken == nil) else { throw SupabaseError.invalidResponse }
            return signup
        } catch {
            throw SupabaseError.invalidResponse
        }
    }

    func verifyRegistration(email: String, code: String) async throws -> SupabaseAuthSession {
        try await verifyCode(email: email, code: code, type: "signup")
    }

    func resendRegistrationEmail(email: String) async throws {
        let result = try await request(
            method: "POST",
            path: "resend",
            body: try JSONSerialization.data(withJSONObject: [
                "type": "signup", "email": Self.normalizeEmail(email)
            ])
        )
        guard result.succeeded else { throw decodeError(result) }
    }

    func requestPasswordReset(email: String) async throws {
        let result = try await request(
            method: "POST",
            path: "recover",
            body: try Self.emailData(email)
        )
        guard result.succeeded else { throw decodeError(result) }
    }

    func resetPassword(email: String, code: String, password: String) async throws -> SupabaseAuthSession {
        // Step 1: exchange the recovery code for a session.
        let verification = try await verifyCode(email: email, code: code, type: "recovery")
        // Step 2: set the new password on the authenticated session.
        let update = try await request(
            method: "PUT",
            path: "user",
            accessToken: verification.accessToken,
            body: try JSONSerialization.data(withJSONObject: ["password": password])
        )
        guard update.succeeded else { throw decodeError(update) }
        return verification
    }

    func refresh(refreshToken: String) async throws -> SupabaseAuthSession {
        let result = try await request(
            method: "POST",
            path: "token",
            queryItems: [URLQueryItem(name: "grant_type", value: "refresh_token")],
            body: try JSONSerialization.data(withJSONObject: ["refresh_token": refreshToken])
        )
        guard result.succeeded else { throw decodeError(result) }
        return try decodeSession(result.data)
    }

    func logout(accessToken: String) async {
        _ = try? await request(
            method: "POST", path: "logout", queryItems: [URLQueryItem(name: "scope", value: "local")], accessToken: accessToken
        )
    }

    private func decodeSession(_ data: Data) throws -> SupabaseAuthSession {
        do {
            return try JSONDecoder().decode(SupabaseAuthSession.self, from: data)
        } catch {
            throw SupabaseError.invalidResponse
        }
    }
}
