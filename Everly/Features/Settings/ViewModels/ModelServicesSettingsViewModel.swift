import Foundation
import Observation

@MainActor
@Observable
final class ModelServicesSettingsViewModel {
    private let repository: any ModelConfigurationRepository
    private let modelDiscovery: any ModelDiscovering
    private var configurations: [ModelCapability: ModelServiceConfiguration] = [:]
    private var activeDiscoveryID: UUID?
    var onInteractiveWorkStart: (@MainActor () -> Void)?

    private(set) var loadState: FeatureLoadState = .idle
    private(set) var connectionState: ModelConnectionState = .idle
    private(set) var availableModels: [DiscoveredModel] = []
    /// Nested editor route inside the model services settings page.
    var selectedCapability: ModelCapability?

    init(
        repository: any ModelConfigurationRepository,
        modelDiscovery: any ModelDiscovering
    ) {
        self.repository = repository
        self.modelDiscovery = modelDiscovery
    }

    func load() {
        loadState = .loading
        do {
            let storedConfigurations = try repository.fetchConfigurations()
            configurations = Dictionary(
                storedConfigurations.map { ($0.capability, $0) },
                uniquingKeysWith: { _, latest in latest }
            )
            loadState = .loaded
        } catch {
            loadState = .failed(EverlyError.persistenceFailed.localizedDescription)
        }
    }

    func configuration(for capability: ModelCapability) -> ModelServiceConfiguration? {
        configurations[capability]
    }

    /// Local readiness only. Provider availability is established by a real request.
    var hasUsableChatConfiguration: Bool {
        guard let configuration = configurations[.chat], configuration.isEnabled else { return false }
        return !configuration.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func draft(for capability: ModelCapability) -> ModelServiceDraft {
        ModelServiceDraft(capability: capability, configuration: configurations[capability])
    }

    func detail(for capability: ModelCapability) -> String {
        let configuration = configurations[capability]
        if capability == .vision, configuration?.followsChatConfiguration ?? true {
            return AppLocalization.string("跟随对话模型")
        }
        let modelName = configuration?.modelName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return modelName.isEmpty ? AppLocalization.string("尚未配置") : modelName
    }

    func status(for capability: ModelCapability) -> String {
        let configuration = configurations[capability]
        if capability == .vision, configuration?.followsChatConfiguration ?? true {
            return configurations[.chat]?.isEnabled == true
                ? AppLocalization.string("已启用")
                : AppLocalization.string("待配置对话模型")
        }
        guard let configuration else { return AppLocalization.string("未配置") }
        return configuration.isEnabled
            ? AppLocalization.string("已启用")
            : AppLocalization.string("已停用")
    }

    func isEffectivelyEnabled(_ capability: ModelCapability) -> Bool {
        let configuration = configurations[capability]
        if capability == .vision, configuration?.followsChatConfiguration ?? true {
            return configurations[.chat]?.isEnabled == true
        }
        return configuration?.isEnabled == true
    }

    func discoverModels(using draft: ModelServiceDraft) async {
        let baseURL = draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !baseURL.isEmpty else {
            availableModels = []
            connectionState = .failed(ModelServiceError.baseURLRequired.localizedDescription)
            return
        }

        let discoveryID = UUID()
        onInteractiveWorkStart?()
        activeDiscoveryID = discoveryID
        availableModels = []
        connectionState = .loading

        do {
            let models = try await modelDiscovery.discoverModels(
                baseURL: baseURL,
                apiKey: draft.apiKey
            )
            try Task.checkCancellation()
            guard activeDiscoveryID == discoveryID else { return }
            availableModels = models
            connectionState = models.isEmpty ? .empty : .loaded
        } catch is CancellationError {
            guard activeDiscoveryID == discoveryID else { return }
            connectionState = .idle
        } catch {
            guard activeDiscoveryID == discoveryID else { return }
            availableModels = []
            connectionState = .failed(userMessage(for: error))
        }
    }

    func cancelDiscovery() {
        activeDiscoveryID = nil
        connectionState = .idle
        availableModels = []
    }

    func resetConnectionState() {
        activeDiscoveryID = nil
        connectionState = .idle
        availableModels = []
    }

    func save(_ draft: ModelServiceDraft) throws {
        var normalizedDraft = draft
        normalizedDraft.baseURL = draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        normalizedDraft.apiKey = draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        normalizedDraft.modelName = draft.modelName.trimmingCharacters(in: .whitespacesAndNewlines)

        let followsChat = draft.capability == .vision && draft.followsChatConfiguration
        if normalizedDraft.isEnabled && !followsChat {
            guard !normalizedDraft.baseURL.isEmpty else { throw ModelServiceError.baseURLRequired }
            _ = try ModelServiceEndpointValidator.validatedBaseURL(normalizedDraft.baseURL)
            guard !normalizedDraft.modelName.isEmpty else { throw ModelServiceError.modelNameRequired }
        }

        let configuration = ModelServiceConfiguration(
            capability: normalizedDraft.capability,
            baseURL: followsChat ? "" : normalizedDraft.baseURL,
            apiKey: followsChat ? "" : normalizedDraft.apiKey,
            modelName: followsChat ? "" : normalizedDraft.modelName,
            isEnabled: normalizedDraft.isEnabled,
            followsChatConfiguration: followsChat,
            updatedAt: .now
        )
        do {
            try repository.save(configuration)
            configurations[configuration.capability] = configuration
        } catch let error as ModelServiceError {
            throw error
        } catch {
            throw EverlyError.persistenceFailed
        }
    }

    func deleteConfiguration(for capability: ModelCapability) throws {
        do {
            try repository.deleteConfiguration(capability: capability)
            configurations[capability] = nil
        } catch {
            throw EverlyError.persistenceFailed
        }
    }

    func resolvedConfiguration(
        for capability: ModelCapability,
        characterChatModelOverride: String? = nil
    ) throws -> ModelServiceConfiguration {
        try ModelConfigurationResolver(configurations: Array(configurations.values))
            .configuration(
                for: capability,
                characterChatModelOverride: characterChatModelOverride
            )
    }

    private func userMessage(for error: Error) -> String {
        if let localizedError = error as? LocalizedError,
           let description = localizedError.errorDescription {
            return description
        }
        return ModelServiceError.networkUnavailable.localizedDescription
    }
}
