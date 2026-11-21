import Foundation
import Observation

@MainActor
@Observable
final class BackupExportViewModel {
    struct Export: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private let repository: any BackupSnapshotReading
    private let archive: BackupArchive
    private var operation: Task<Void, Never>?
    private var operationID: UUID?
    private(set) var progress: BackupArchive.Progress?
    private(set) var errorMessage: String?
    private(set) var export: Export?

    var isExporting: Bool { operationID != nil }

    init(repository: any BackupSnapshotReading, archive: BackupArchive) {
        self.repository = repository
        self.archive = archive
    }

    func start(password: String, confirmation: String) {
        guard !isExporting, export == nil else { return }
        guard !password.isEmpty, password == confirmation else {
            errorMessage = AppLocalization.string("请确认两次输入的备份密码一致。")
            return
        }

        let id = UUID()
        operationID = id
        errorMessage = nil
        let archive = self.archive
        operation = Task { [weak self] in
            defer {
                if let self, self.operationID == id {
                    self.operation = nil
                    self.operationID = nil
                    self.progress = nil
                }
            }
            do {
                try Task.checkCancellation()
                guard let snapshot = try self?.repository.snapshot() else { return }
                let url = try await archive.export(snapshot, password: password) { [weak self] phase in
                    await self?.updateProgress(phase, for: id)
                }
                guard let self, self.operationID == id, !Task.isCancelled else {
                    await archive.discardExport(url)
                    return
                }
                self.export = Export(url: url)
            } catch is CancellationError {
                // Cancellation returns the form to a reusable state.
            } catch {
                guard let self, self.operationID == id, !Task.isCancelled else { return }
                self.errorMessage = AppLocalization.string("无法创建加密备份。请检查存储空间和媒体文件。")
            }
        }
    }

    private func updateProgress(_ value: BackupArchive.Progress, for id: UUID) {
        if operationID == id { progress = value }
    }

    func cancel() {
        operation?.cancel()
    }

    func dismissExport() {
        guard let url = export?.url else { return }
        export = nil
        let archive = self.archive
        Task { await archive.discardExport(url) }
    }

    func clearError() {
        errorMessage = nil
    }
}
