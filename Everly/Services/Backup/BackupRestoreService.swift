import Foundation

@MainActor
final class BackupRestoreService {
    struct Summary: Equatable, Sendable {
        let counts: BackupMergeReport
        let keylessServices: Int
    }

    enum Failure: Error {
        case mediaUnavailable
        case localDataChanged
    }

    private let archive: BackupArchive
    private let repository: SwiftDataBackupRestoreRepository
    private let media: (any BackupMediaInstalling)?
    private let references: any LocalDataRepository
    private let logger = SafeLogger(category: "BackupRestore")

    init(
        archive: BackupArchive, repository: SwiftDataBackupRestoreRepository,
        media: (any BackupMediaInstalling)?, references: any LocalDataRepository
    ) {
        self.archive = archive
        self.repository = repository
        self.media = media
        self.references = references
    }

    func prepare(file: URL, password: String) async throws -> BackupArchive.PreparedImport {
        guard media != nil else { throw Failure.mediaUnavailable }
        return try await archive.prepareImport(at: file, password: password)
    }

    func summary(for prepared: BackupArchive.PreparedImport) throws -> Summary {
        try summary(of: repository.plan(prepared.manifest, at: .now))
    }

    func discard(_ prepared: BackupArchive.PreparedImport) async {
        await archive.discardImport(prepared)
    }

    func recoverInterruptedRestore() async throws {
        if let media {
            try await media.reconcileRestoreMedia(keeping: references.referencedMediaPaths())
        }
        await archive.removeAbandonedImports()
    }

    /// Rechecks the user-confirmed counts and the destination immediately
    /// before committing. The only suspension in this sequence installs media.
    func restore(_ prepared: BackupArchive.PreparedImport, confirmed: Summary) async throws -> Summary {
        guard let media else { throw Failure.mediaUnavailable }
        try await media.reconcileRestoreMedia(keeping: references.referencedMediaPaths())
        let plan = try repository.plan(prepared.manifest, at: .now)
        guard try summary(of: plan) == confirmed else { throw Failure.localDataChanged }
        let paths = plan.incomingMediaPaths
        let files = prepared.manifest.media.filter { paths.contains($0.path) }
        guard Set(files.map(\.path)) == paths else { throw BackupArchive.Failure.invalidMediaList }
        do {
            try await media.installRestoreMedia(files, from: prepared.mediaDirectory, retiring: plan.retiredMediaPaths)
            try Task.checkCancellation()
            let current = try repository.plan(prepared.manifest, at: .now)
            guard try summary(of: current) == confirmed,
                  current.incomingMediaPaths == paths, current.retiredMediaPaths == plan.retiredMediaPaths,
                  current.changes == plan.changes else { throw Failure.localDataChanged }
            try repository.commit(current)
        } catch {
            await reconcile(media)
            throw error
        }
        await reconcile(media)
        return confirmed
    }

    private func summary(of plan: BackupBusinessMerge) throws -> Summary {
        Summary(counts: plan.report, keylessServices: try repository.keylessServices(importedBy: plan))
    }

    private func reconcile(_ media: any BackupMediaInstalling) async {
        do {
            try await media.reconcileRestoreMedia(keeping: references.referencedMediaPaths())
        } catch {
            logger.error("Restore media journal requires startup recovery.")
        }
    }
}
