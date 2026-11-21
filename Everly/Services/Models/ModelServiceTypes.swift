import Foundation

/// A provider model returned by the OpenAI-compatible model discovery endpoint.
struct DiscoveredModel: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let owner: String?
}

/// Stable connection states shared by the settings UI and tests.
enum ModelConnectionState: Equatable, Sendable {
    case idle
    case loading
    case loaded
    case empty
    case failed(String)
}

/// Editable values for one model capability. API keys remain local to this value and persistence.
struct ModelServiceDraft: Equatable, Sendable {
    let capability: ModelCapability
    var baseURL: String
    var apiKey: String
    var modelName: String
    var isEnabled: Bool
    var followsChatConfiguration: Bool

    init(capability: ModelCapability, configuration: ModelServiceConfiguration? = nil) {
        self.capability = capability
        baseURL = configuration?.baseURL ?? ""
        apiKey = configuration?.apiKey ?? ""
        modelName = configuration?.modelName ?? ""
        isEnabled = configuration?.isEnabled ?? (capability == .vision)
        followsChatConfiguration = configuration?.followsChatConfiguration ?? (capability == .vision)
    }

    var discoveryInputID: Int {
        var hasher = Hasher()
        hasher.combine(baseURL)
        hasher.combine(apiKey)
        return hasher.finalize()
    }
}

/// Resolves a requested capability without coupling request code to persistence details.
struct ModelConfigurationResolver: Sendable {
    private let configurations: [ModelCapability: ModelServiceConfiguration]

    init(configurations: [ModelServiceConfiguration]) {
        self.configurations = Dictionary(
            configurations.map { ($0.capability, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
    }

    func configuration(
        for capability: ModelCapability,
        characterChatModelOverride: String? = nil
    ) throws -> ModelServiceConfiguration {
        let requestedConfiguration = configurations[capability]
        if let requestedConfiguration, !requestedConfiguration.isEnabled {
            throw ModelServiceError.capabilityNotConfigured
        }
        let followsChat = capability == .vision
            && (requestedConfiguration?.followsChatConfiguration ?? true)
        let sourceCapability: ModelCapability = followsChat ? .chat : capability

        guard var configuration = configurations[sourceCapability], configuration.isEnabled else {
            throw ModelServiceError.capabilityNotConfigured
        }

        if capability == .chat,
           let override = characterChatModelOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            configuration.modelName = override
        }

        guard !configuration.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ModelServiceError.modelNameRequired
        }
        configuration.capability = capability
        return configuration
    }
}

/// Errors crossing the model service boundary. They deliberately exclude request and response bodies.
enum ModelServiceError: Error, Equatable, LocalizedError, Sendable {
    case invalidBaseURL
    case insecurePublicHTTP
    case capabilityNotConfigured
    case baseURLRequired
    case modelNameRequired
    case authenticationFailed
    case accessDenied
    case endpointNotFound
    case modelUnavailable
    case rateLimited
    case serviceUnavailable
    case httpStatus(Int)
    case networkUnavailable
    case timedOut
    case invalidResponse
    case decodingFailed

    /// Scheduled work may retry transient failures through its bounded ledger.
    var isTransientForScheduledWork: Bool {
        switch self {
        case .rateLimited, .serviceUnavailable, .networkUnavailable, .timedOut:
            true
        case .httpStatus(let code):
            (500...599).contains(code)
        default:
            false
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            AppLocalization.string("模型服务地址无效。")
        case .insecurePublicHTTP:
            AppLocalization.string("公网模型服务必须使用 HTTPS。")
        case .capabilityNotConfigured:
            AppLocalization.string("此模型能力尚未配置或启用。")
        case .baseURLRequired:
            AppLocalization.string("请输入 Base URL。")
        case .modelNameRequired:
            AppLocalization.string("请输入模型名称。")
        case .authenticationFailed:
            AppLocalization.string("鉴权失败，请检查 API Key。")
        case .accessDenied:
            AppLocalization.string("模型服务拒绝了当前请求。")
        case .endpointNotFound:
            AppLocalization.string("模型服务不支持此接口。")
        case .modelUnavailable:
            AppLocalization.string("所选模型不存在或暂不可用。")
        case .rateLimited:
            AppLocalization.string("请求过于频繁，请稍后重试。")
        case .serviceUnavailable:
            AppLocalization.string("模型服务暂不可用，请稍后重试。")
        case .httpStatus(let statusCode):
            AppLocalization.format("model_http_status_format", statusCode)
        case .networkUnavailable:
            AppLocalization.string("无法连接模型服务，请检查网络和地址。")
        case .timedOut:
            AppLocalization.string("模型服务响应超时，请重试。")
        case .invalidResponse:
            AppLocalization.string("模型服务返回了无效响应。")
        case .decodingFailed:
            AppLocalization.string("无法解析模型服务响应。")
        }
    }
}
