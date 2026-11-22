import Foundation

/// Account state returned by `get_my_account_state()` in one round trip.
struct EverlyAccountState: Decodable, Sendable, Equatable {
    struct Access: Decodable, Sendable, Equatable {
        let effectiveTier: String
        let source: String

        enum CodingKeys: String, CodingKey {
            case effectiveTier = "effective_tier"
            case source
        }

        var tier: SubscriptionTier {
            SubscriptionTier(rawValue: effectiveTier) ?? .free
        }
    }

    struct Subscription: Decodable, Sendable, Equatable {
        let status: String
        let plan: String
        let billingInterval: EverlyStoreProduct.BillingInterval?
        let periodEnd: Date?
        let cancelAtPeriodEnd: Bool
        let scheduledPlan: String?

        enum CodingKeys: String, CodingKey {
            case status, plan
            case billingInterval = "billing_interval"
            case periodEnd = "period_end"
            case cancelAtPeriodEnd = "cancel_at_period_end"
            case scheduledPlan = "scheduled_plan"
        }

        var isActive: Bool {
            plan != SubscriptionTier.free.rawValue && (status == "active" || status == "trialing")
        }

        func matches(_ product: EverlyStoreProduct) -> Bool {
            guard isActive, case let .subscription(tier, interval) = product.kind else { return false }
            return plan == tier.rawValue && billingInterval == interval
        }
    }

    struct Credits: Decodable, Sendable, Equatable {
        let available: Int64
        let reserved: Int64
    }

    struct TierLimits: Decodable, Sendable, Equatable {
        let maxCharacters: Int?
        let maxConversationsPerCharacter: Int?
        let largeDocumentParsing: Bool
        let dailyAutonomousInteractions: Int?

        enum CodingKeys: String, CodingKey {
            case maxCharacters = "max_characters"
            case maxConversationsPerCharacter = "max_conversations_per_character"
            case largeDocumentParsing = "large_document_parsing"
            case dailyAutonomousInteractions = "daily_autonomous_interactions"
        }
    }

    struct UsageToday: Decodable, Sendable, Equatable {
        let autonomousInteraction: Int?
        let largeDocumentParsing: Int?

        enum CodingKeys: String, CodingKey {
            case autonomousInteraction = "autonomous_interaction"
            case largeDocumentParsing = "large_document_parsing"
        }
    }

    let access: Access
    let subscription: Subscription
    let credits: Credits
    let limits: TierLimits
    let pricing: [String: Int64]
    let usageToday: UsageToday

    enum CodingKeys: String, CodingKey {
        case access, subscription, credits, limits, pricing
        case usageToday = "usage_today"
    }
}

/// The four subscription tiers. Order defines upgrade/downgrade direction.
enum SubscriptionTier: String, CaseIterable, Identifiable, Sendable, Comparable {
    case free
    case base
    case pro
    case ultra

    var id: Self { self }

    var displayName: String {
        switch self {
        case .free: AppLocalization.string("Free")
        case .base: AppLocalization.string("Base")
        case .pro: AppLocalization.string("Pro")
        case .ultra: AppLocalization.string("Ultra")
        }
    }

    var sortOrder: Int {
        switch self {
        case .free: 0
        case .base: 1
        case .pro: 2
        case .ultra: 3
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.sortOrder < rhs.sortOrder }
}

/// One store product (subscription or credit pack) from the client-side
/// catalog presentation.
struct EverlyStoreProduct: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case subscription(tier: SubscriptionTier, interval: BillingInterval)
        case credits(amount: Int64)
    }

    enum BillingInterval: String, CaseIterable, Decodable, Hashable, Sendable {
        case monthly
        case annual

        var title: String {
            AppLocalization.string(self == .monthly ? "月付" : "年付")
        }
    }

    let productCode: String
    let kind: Kind
    let priceCNY: Double
    let displayOrder: Int

    var id: String {
        if case let .subscription(_, interval) = kind {
            return "\(productCode):\(interval.rawValue)"
        }
        return productCode
    }
}

/// One credit statement entry from `get_my_credit_statement()`.
struct EverlyCreditStatementEntry: Decodable, Identifiable, Sendable, Equatable {
    let category: String
    let amount: Int64
    let occurredAt: Date
    let capability: String?
    let reference: String

    enum CodingKeys: String, CodingKey {
        case category, amount, capability, reference
        case occurredAt = "occurred_at"
    }

    var id: String { "\(reference)#\(occurredAt.timeIntervalSince1970)" }

    var displayCategory: String {
        switch category {
        case "ai_usage":
            let capabilityName: String
            switch capability {
            case "chat": capabilityName = AppLocalization.string("对话")
            case "vision": capabilityName = AppLocalization.string("视觉理解")
            case "image": capabilityName = AppLocalization.string("图片生成")
            default: capabilityName = AppLocalization.string("AI 调用")
            }
            return capabilityName
        case "expiration": return AppLocalization.string("积分过期")
        case "refund": return AppLocalization.string("退款")
        case "signup_bonus": return AppLocalization.string("注册赠送")
        case "subscription_grant": return AppLocalization.string("订阅赠送")
        case "purchase": return AppLocalization.string("积分充值")
        case "grant": return AppLocalization.string("积分发放")
        default: return AppLocalization.string("调整")
        }
    }
}

protocol SupabaseAccountServicing: Sendable {
    func accountState(accessToken: String) async throws -> EverlyAccountState
    func userUID(accessToken: String) async throws -> Int?
    func creditStatement(
        direction: String, limit: Int, before: Date?, accessToken: String
    ) async throws -> [EverlyCreditStatementEntry]
    /// Simulated checkout through the subscription-simulator edge function.
    func checkout(
        productCode: String,
        billingInterval: String?,
        accessToken: String
    ) async throws -> EverlyAccountState
    /// Cancels auto-renewal at period end.
    func cancelSubscriptionAtPeriodEnd(accessToken: String) async throws -> EverlyAccountState
    func deleteAccount(email: String, accessToken: String) async throws
}

final class SupabaseAccountService: SupabaseAccountServicing {
    private let transport: any SupabaseTransporting

    init(transport: any SupabaseTransporting = SupabaseURLSessionTransport()) {
        self.transport = transport
    }

    // MARK: - REST RPC

    private func rpc(
        _ name: String,
        arguments: [String: Any?],
        accessToken: String
    ) async throws -> Data {
        var request = URLRequest(url: SupabaseConfiguration.restBaseURL.appendingPathComponent("rpc/\(name)"))
        request.httpMethod = "POST"
        request.setValue(SupabaseConfiguration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONSerialization.data(withJSONObject: arguments)
        let result = try await transport.send(request)
        guard result.succeeded else { throw decodeError(result) }
        return result.data
    }

    private func decodeError(_ response: SupabaseTransportResponse) -> SupabaseError {
        let payload = try? JSONDecoder().decode(SupabaseErrorPayload.self, from: response.data)
        return SupabaseError.from(rpcMessage: payload?.message ?? "", status: response.statusCode)
    }

    // MARK: - SupabaseAccountServicing

    func userUID(accessToken: String) async throws -> Int? {
        let data = try await rpc("get_my_uid", arguments: [:], accessToken: accessToken)
        return try JSONDecoder().decode(Int?.self, from: data)
    }

    func accountState(accessToken: String) async throws -> EverlyAccountState {
        let data = try await rpc("get_my_account_state", arguments: [:], accessToken: accessToken)
        do {
            return try JSONDecoder.everly.decode(EverlyAccountState.self, from: data)
        } catch {
            throw SupabaseError.invalidResponse
        }
    }

    func creditStatement(
        direction: String,
        limit: Int,
        before: Date?,
        accessToken: String
    ) async throws -> [EverlyCreditStatementEntry] {
        var arguments: [String: Any?] = [
            "p_direction": direction,
            "p_limit": limit,
        ]
        if let before {
            arguments["p_before_at"] = ISO8601DateFormatter().string(from: before)
        }
        let data = try await rpc("get_my_credit_statement", arguments: arguments, accessToken: accessToken)
        do {
            return try JSONDecoder.everly.decode([EverlyCreditStatementEntry].self, from: data)
        } catch {
            throw SupabaseError.invalidResponse
        }
    }

    func checkout(
        productCode: String,
        billingInterval: String?,
        accessToken: String
    ) async throws -> EverlyAccountState {
        let state = try await simulatorCall(
            action: "checkout",
            body: [
                "product_code": productCode,
                "billing_interval": billingInterval,
            ],
            accessToken: accessToken
        )
        return state
    }

    func cancelSubscriptionAtPeriodEnd(accessToken: String) async throws -> EverlyAccountState {
        try await simulatorCall(
            action: "cancel_at_period_end",
            body: [:],
            accessToken: accessToken
        )
    }

    func deleteAccount(email: String, accessToken: String) async throws {
        var request = URLRequest(url: SupabaseConfiguration.functionURL("delete-account"))
        request.httpMethod = "POST"
        request.setValue(SupabaseConfiguration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "confirm_email": email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        ])
        let result = try await transport.send(request)
        guard result.succeeded else { throw decodeError(result) }
    }

    // MARK: - Edge function

    private func simulatorCall(
        action: String,
        body: [String: Any?],
        accessToken: String
    ) async throws -> EverlyAccountState {
        var request = URLRequest(url: SupabaseConfiguration.functionURL("subscription-simulator"))
        request.httpMethod = "POST"
        request.setValue(SupabaseConfiguration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        var payload: [String: Any?] = ["action": action]
        for (key, value) in body {
            payload[key] = value
        }
        payload["event_key"] = UUID().uuidString
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let result = try await transport.send(request)
        guard result.succeeded else { throw decodeError(result) }
        do {
            return try JSONDecoder.everly.decode(EverlyAccountState.self, from: result.data)
        } catch {
            throw SupabaseError.invalidResponse
        }
    }
}

extension JSONDecoder {
    /// Shared decoder for server JSON: snake_case keys are explicit in the
    /// models; dates arrive as ISO 8601.
    static let everly: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
