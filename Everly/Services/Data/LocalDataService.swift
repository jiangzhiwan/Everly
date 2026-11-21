import Foundation

/// Coordinates SwiftData deletion with the media store's recoverable transaction.
@MainActor
protocol LocalDataManaging: AnyObject {
    func usage() async throws -> LocalDataUsage
    func clear(
        categories: Set<LocalDataCategory>,
        deletesAllBusinessData: Bool
    ) async throws
    func deleteModelConfigurations() async throws
    func recoverPendingDeletions() async throws
}

@MainActor
final class LocalDataService: LocalDataManaging {
    private let repository: any LocalDataRepository
    private let modelConfigurationRepository: any ModelConfigurationRepository
    private let mediaStore: any MediaStoring
    private let logger: any AppLogging

    init(
        repository: any LocalDataRepository,
        modelConfigurationRepository: any ModelConfigurationRepository,
        mediaStore: any MediaStoring,
        logger: any AppLogging = SafeLogger(category: "LocalData")
    ) {
        self.repository = repository
        self.modelConfigurationRepository = modelConfigurationRepository
        self.mediaStore = mediaStore
        self.logger = logger
    }

    func usage() async throws -> LocalDataUsage {
        var usage = try repository.usageEstimate()
        async let imageBytes = mediaStore.storageUsage(kind: .image)
        async let audioBytes = mediaStore.storageUsage(kind: .audio)
        async let fileBytes = mediaStore.storageUsage(kind: .file)
        do {
            usage.images = try await imageBytes
            usage.audio = try await audioBytes
            usage.files += try await fileBytes
            return usage
        } catch {
            throw EverlyError.storageUnavailable
        }
    }

    func clear(
        categories: Set<LocalDataCategory>,
        deletesAllBusinessData: Bool
    ) async throws {
        try Task.checkCancellation()
        let plan = try repository.makeDeletionPlan(
            categories: categories,
            deletesAllBusinessData: deletesAllBusinessData
        )
        let transaction = try await mediaStore.stageDeletion(
            relativePaths: Array(plan.mediaRelativePaths)
        )
        do {
            try Task.checkCancellation()
            try repository.apply(plan)
        } catch {
            do {
                try await mediaStore.rollbackDeletion(transaction)
            } catch {
                logger.error("Pending local-data rollback requires recovery.")
            }
            throw error
        }

        do {
            try await mediaStore.commitDeletion(transaction)
        } catch {
            logger.error("Pending local-data deletion requires recovery.")
        }

        // Category cleanup must not sweep files that another feature has just staged for import.
        if deletesAllBusinessData {
            do {
                let referencedPaths = try repository.referencedMediaPaths()
                try await mediaStore.removeOrphanedFiles(keeping: referencedPaths)
            } catch {
                logger.error("Orphaned local media cleanup requires a later retry.")
            }
        }
    }

    func deleteModelConfigurations() async throws {
        try modelConfigurationRepository.deleteAllConfigurations()
    }

    func recoverPendingDeletions() async throws {
        for transaction in try await mediaStore.pendingDeletionTransactions() {
            let retained = Set(try repository.referencedMediaPaths().map(MediaPathIdentity.comparisonKey))
            if transaction.relativePaths.contains(where: { retained.contains(MediaPathIdentity.comparisonKey($0)) }) {
                try await mediaStore.rollbackDeletion(transaction)
            } else {
                try await mediaStore.commitDeletion(transaction)
            }
        }
    }
}
