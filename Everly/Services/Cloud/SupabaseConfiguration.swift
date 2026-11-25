import Foundation

/// Everly cloud backend configuration. The anon key is public by design
/// (row-level security protects every table); the service-role key never
/// leaves the server.
enum SupabaseConfiguration {
    static let projectURL = URL(string: "https://ffkzzrzxfsquvjrvdkll.supabase.co")!
    static let anonKey = "sb_publishable_gkeYFtel1U35xqwsdaIXGQ_xC0ejEok"

    static var restBaseURL: URL { projectURL.appendingPathComponent("rest/v1") }
    static var authBaseURL: URL { projectURL.appendingPathComponent("auth/v1") }
    static var storageBaseURL: URL { projectURL.appendingPathComponent("storage/v1") }

    /// Edge function endpoint for a deployed function slug.
    static func functionURL(_ slug: String) -> URL {
        projectURL.appendingPathComponent("functions/v1/\(slug)")
    }
}

/// Typed errors surfaced by the cloud layer. The login UI maps these to
/// friendly copy; nothing here leaks provider payloads.
enum SupabaseError: Error, Equatable {
    case networkUnavailable
    case invalidResponse
    case authenticationRequired
    case emailNotConfirmed
    case invalidCredentials
    case userAlreadyExists
    case rateLimited
    case weakPassword
    case verificationCodeInvalid
    case insufficientPeachCoins
    case insufficientCredits
    case featureLimitReached
    case featureNotAvailable
    case requestTooLarge
    case duplicateRequest
    case accountDeletionFailed
    case simulationDisabled
    case serverError(status: Int)

    /// Maps a Supabase Auth error payload to a typed case. Matches both the
    /// GoTrue `error_code` field and human-readable `msg`/`message` text so
    /// mapping does not depend on which of the two the server filled in.
    static func from(authMessage: String, status: Int, errorCode: String? = nil) -> SupabaseError {
        let message = authMessage.lowercased()
        let code = errorCode?.lowercased() ?? ""
        if status == 429 { return .rateLimited }
        if code == "over_email_send_rate_limit" || code == "over_request_rate_limit"
            || code == "over_sms_send_rate_limit" {
            return .rateLimited
        }
        if code == "invalid_credentials"
            || message.contains("invalid login credentials") || message.contains("invalid_credentials") {
            return .invalidCredentials
        }
        if code == "email_exists" || code == "user_already_exists"
            || message.contains("already registered") || message.contains("user already exists") {
            return .userAlreadyExists
        }
        if code == "email_not_confirmed" || message.contains("email not confirmed") {
            return .emailNotConfirmed
        }
        if code == "weak_password"
            || message.contains("password should be at least") || message.contains("weak") {
            return .weakPassword
        }
        if code == "otp_expired" || code == "otp_disabled" {
            return .verificationCodeInvalid
        }
        if ["refresh_token_not_found", "refresh_token_already_used", "session_not_found",
            "user_not_found", "session_expired", "bad_jwt"].contains(code) {
            return .authenticationRequired
        }
        if code == "validation_failed" || code == "bad_json" {
            return .invalidResponse
        }
        if message.contains("over_email_send_rate_limit")
            || message.contains("rate limit") {
            return .rateLimited
        }
        if status == 401 { return .authenticationRequired }
        return .serverError(status: status)
    }

    /// Maps a REST/RPC error payload to a typed case.
    static func from(rpcMessage: String, status: Int) -> SupabaseError {
        let message = rpcMessage.lowercased()
        if message.contains("authentication_required") { return .authenticationRequired }
        if message.contains("insufficient_peach_coins") { return .insufficientPeachCoins }
        if message.contains("insufficient_credits") { return .insufficientCredits }
        if message.contains("feature_limit_reached") { return .featureLimitReached }
        if message.contains("feature_not_available") { return .featureNotAvailable }
        if message.contains("duplicate_request_key") { return .duplicateRequest }
        if message.contains("rate limit") || status == 429 { return .rateLimited }
        if status == 401 || message.contains("jwt expired") || message.contains("invalid jwt") {
            return .authenticationRequired
        }
        return .serverError(status: status)
    }
}

/// Decodes the error body Supabase returns. GoTrue auth responses use
/// `msg`/`error_code`; REST/RPC and edge functions use `message`. Both shapes
/// decode into the same `message`/`code` pair.
struct SupabaseErrorPayload: Decodable {
    let message: String?
    let hint: String?
    let code: String?

    private enum CodingKeys: String, CodingKey {
        case message, hint, code
        case authMessage = "msg"
        case authErrorCode = "error_code"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        message = try container.decodeIfPresent(String.self, forKey: .message)
            ?? container.decodeIfPresent(String.self, forKey: .authMessage)
        hint = try container.decodeIfPresent(String.self, forKey: .hint)
        code = SupabaseErrorPayload.decodeCode(from: container)
    }

    /// GoTrue fills `code` with the numeric HTTP status and `error_code` with
    /// the machine-readable string; REST/RPC use `code` as a string. Accept
    /// both shapes for `code` itself.
    private static func decodeCode(from container: KeyedDecodingContainer<CodingKeys>) -> String? {
        if let authCode = try? container.decodeIfPresent(String.self, forKey: .authErrorCode) {
            return authCode
        }
        if let stringCode = try? container.decodeIfPresent(String.self, forKey: .code) {
            return stringCode
        }
        if let intCode = try? container.decodeIfPresent(Int.self, forKey: .code) {
            return String(intCode)
        }
        return nil
    }
}

/// One HTTP round-trip result, transport-agnostic for tests.
struct SupabaseTransportResponse: Sendable {
    let data: Data
    let statusCode: Int

    var succeeded: Bool { (200..<300).contains(statusCode) }
}

/// Transport abstraction so tests can drive every service without a network.
protocol SupabaseTransporting: Sendable {
    func send(_ request: URLRequest) async throws -> SupabaseTransportResponse
}

actor SupabaseURLSessionTransport: SupabaseTransporting {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    func send(_ request: URLRequest) async throws -> SupabaseTransportResponse {
        do {
            let (data, response) = try await session.data(for: request)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            return SupabaseTransportResponse(data: data, statusCode: statusCode)
        } catch let error as URLError where error.code == .cancelled {
            throw error
        } catch is URLError {
            throw SupabaseError.networkUnavailable
        }
    }
}
