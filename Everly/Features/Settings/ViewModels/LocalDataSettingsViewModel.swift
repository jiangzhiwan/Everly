import Foundation
import Observation

@MainActor
@Observable
final class LocalDataSettingsViewModel {
    private let service: any LocalDataManaging
    private let resourceUsage: any ResourceUsageRepository
    private(set) var today: [ResourceUsageRecord]?

    private(set) var usage = LocalDataUsage.zero
    private(set) var loadState: FeatureLoadState = .idle
    private(set) var isClearing = false
    private(set) var errorMessage: String?

    init(service: any LocalDataManaging, resourceUsage: any ResourceUsageRepository) {
        self.service = service
        self.resourceUsage = resourceUsage
    }

    func load() async {
        loadState = .loading
        errorMessage = nil
        do {
            usage = try await service.usage()
            today = try resourceUsage.usage(dayKey: ModelUsageTracker.dayKey(.now))
            loadState = .loaded
        } catch {
            let message = userMessage(for: error)
            errorMessage = message
            loadState = .failed(message)
        }
    }

    func clear(
        categories: Set<LocalDataCategory>,
        deletesAllBusinessData: Bool
    ) async -> Bool {
        guard !isClearing else { return false }
        isClearing = true
        errorMessage = nil
        defer { isClearing = false }
        do {
            try await service.clear(
                categories: categories,
                deletesAllBusinessData: deletesAllBusinessData
            )
            usage = try await service.usage()
            today = try resourceUsage.usage(dayKey: ModelUsageTracker.dayKey(.now))
            loadState = .loaded
            return true
        } catch is CancellationError {
            return false
        } catch {
            errorMessage = userMessage(for: error)
            return false
        }
    }

    func deleteModelConfigurations() async -> Bool {
        guard !isClearing else { return false }
        isClearing = true
        errorMessage = nil
        defer { isClearing = false }
        do {
            try await service.deleteModelConfigurations()
            usage = try await service.usage()
            today = try resourceUsage.usage(dayKey: ModelUsageTracker.dayKey(.now))
            loadState = .loaded
            return true
        } catch {
            errorMessage = userMessage(for: error)
            return false
        }
    }

    func recoverPendingDeletions() async throws {
        try await service.recoverPendingDeletions()
    }

    func tally(_ kind: ResourceUsageRecord.Kind, media: Bool = false) -> String {
        guard let today else { return "—" }
        return today.filter { $0.kind == kind }.reduce(0) { total, entry in
            Self.add(total, media ? entry.mediaCount : entry.requestCount)
        }.formatted()
    }

    func tokenTally(input: Bool) -> String {
        guard let today else { return "—" }
        let count = today.filter { $0.kind == .chatRequest }.reduce(Int64.zero) { total, entry in
            Self.add(total, input ? entry.inputTokenCount : entry.outputTokenCount)
        }
        return count == 0 ? "—" : count.formatted()
    }

    private static func add<Value: FixedWidthInteger>(_ left: Value, _ right: Value) -> Value {
        let (total, overflow) = left.addingReportingOverflow(right)
        return overflow ? .max : total
    }

    func clearError() {
        errorMessage = nil
    }

    private func userMessage(for error: Error) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription {
            return description
        }
        return EverlyError.persistenceFailed.localizedDescription
    }
}
