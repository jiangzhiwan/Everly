import Foundation
import Observation

@MainActor
@Observable
final class LifeDataSettingsViewModel {
    private let repository: any ProfileRepository
    private let coordinator: any LifeDataCoordinating

    private(set) var settings = EverlyAppSettings.defaults
    private(set) var authorizationStatuses: [LifeDataCapability: LifeDataAuthorizationStatus] = [:]
    private(set) var previews: [LifeDataCapability: String] = [:]
    private(set) var previewErrors: [LifeDataCapability: String] = [:]
    private(set) var activeCapabilities: Set<LifeDataCapability> = []
    private(set) var loadState: FeatureLoadState = .idle
    private(set) var errorMessage: String?

    init(
        repository: any ProfileRepository,
        coordinator: any LifeDataCoordinating
    ) {
        self.repository = repository
        self.coordinator = coordinator
    }

    func load() {
        loadState = .loading
        do {
            settings = try repository.fetchSettings()
            refreshAuthorizationStatuses()
            loadState = .loaded
        } catch {
            loadState = .failed(EverlyError.persistenceFailed.localizedDescription)
        }
    }

    func isEnabled(_ capability: LifeDataCapability) -> Bool {
        switch capability {
        case .location:
            settings.locationEnabled
        case .weather:
            settings.weatherEnabled
        case .calendar:
            settings.calendarEnabled
        case .health:
            settings.healthEnabled
        }
    }

    func authorizationStatus(for capability: LifeDataCapability) -> LifeDataAuthorizationStatus {
        authorizationStatuses[capability] ?? .notDetermined
    }

    func setEnabled(_ isEnabled: Bool, capability: LifeDataCapability) async -> Bool {
        guard !activeCapabilities.contains(capability) else { return false }
        activeCapabilities.insert(capability)
        errorMessage = nil
        previewErrors[capability] = nil
        defer { activeCapabilities.remove(capability) }

        do {
            settings = try await coordinator.setEnabled(isEnabled, capability: capability)
            refreshAuthorizationStatuses()
            if capability == .location, !isEnabled {
                previews[.location] = nil
                previews[.weather] = nil
                previewErrors[.weather] = nil
            } else if !isEnabled {
                previews[capability] = nil
            } else {
                await loadPreview(for: capability)
            }
            return true
        } catch is CancellationError {
            return false
        } catch {
            refreshAuthorizationStatuses()
            errorMessage = userMessage(for: error)
            return false
        }
    }

    func refreshEnabledPreviews() async {
        for capability in LifeDataCapability.allCases where isEnabled(capability) {
            guard !Task.isCancelled else { return }
            await refreshPreview(for: capability)
        }
    }

    func refreshPreview(for capability: LifeDataCapability) async {
        guard isEnabled(capability), !activeCapabilities.contains(capability) else { return }
        activeCapabilities.insert(capability)
        defer { activeCapabilities.remove(capability) }
        await loadPreview(for: capability)
    }

    func canChange(_ capability: LifeDataCapability) -> Bool {
        guard !activeCapabilities.contains(capability) else { return false }
        if isEnabled(capability) { return true }
        if authorizationStatus(for: capability) == .unavailable { return false }
        if capability == .weather, !settings.locationEnabled { return false }
        return true
    }

    func statusTitle(for capability: LifeDataCapability) -> String {
        if activeCapabilities.contains(capability) {
            return AppLocalization.string("正在更新")
        }
        if capability == .weather, !settings.locationEnabled {
            return AppLocalization.string("需要位置")
        }
        switch authorizationStatus(for: capability) {
        case .denied:
            return AppLocalization.string("已拒绝")
        case .restricted:
            return AppLocalization.string("受限")
        case .unavailable:
            return AppLocalization.string("不可用")
        case .authorized:
            return AppLocalization.string(isEnabled(capability) ? "已启用" : "已授权")
        case .notDetermined:
            return AppLocalization.string(isEnabled(capability) ? "已启用" : "未启用")
        }
    }

    private func loadPreview(for capability: LifeDataCapability) async {
        previewErrors[capability] = nil
        do {
            if let preview = try await coordinator.preview(for: capability), !preview.isEmpty {
                previews[capability] = preview
            } else {
                previews[capability] = nil
                previewErrors[capability] = AppLocalization.string("暂时没有可用数据。")
            }
        } catch is CancellationError {
            return
        } catch {
            previews[capability] = nil
            previewErrors[capability] = userMessage(for: error)
        }
    }

    func clearError() {
        errorMessage = nil
    }

    private func refreshAuthorizationStatuses() {
        for capability in LifeDataCapability.allCases {
            let status = coordinator.authorizationStatus(for: capability)
            authorizationStatuses[capability] = status
            if status == .denied || status == .restricted || status == .unavailable {
                previews[capability] = nil
            }
        }
    }

    private func userMessage(for error: Error) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription {
            return description
        }
        return EverlyError.persistenceFailed.localizedDescription
    }
}
