import Foundation
import Observation

@MainActor
@Observable
final class BackupRestoreViewModel {
    private let service: BackupRestoreService
    private var operation: Task<Void, Never>?
    private var prepared: BackupArchive.PreparedImport?
    private(set) var confirmation: BackupRestoreService.Summary?
    private(set) var completed: BackupRestoreService.Summary?
    private(set) var errorMessage: String?
    private(set) var isVerifying = false
    private(set) var isRestoring = false
    var isBusy: Bool { isVerifying || isRestoring }

    init(service: BackupRestoreService) {
        self.service = service
    }

    func verify(file: URL, password: String) {
        guard operation == nil, prepared == nil, !password.isEmpty else { return }
        isVerifying = true
        errorMessage = nil
        let service = self.service
        operation = Task { [weak self] in
            defer {
                self?.isVerifying = false
                self?.operation = nil
            }
            do {
                let value = try await service.prepare(file: file, password: password)
                do {
                    try Task.checkCancellation()
                    guard let self else {
                        await service.discard(value)
                        return
                    }
                    self.confirmation = try service.summary(for: value)
                    self.prepared = value
                } catch {
                    await service.discard(value)
                    throw error
                }
            } catch is CancellationError {
                // The picker and form remain available for retry.
            } catch {
                if !Task.isCancelled { self?.show(error) }
            }
        }
    }

    func restore(
        beforeCommit: @escaping @MainActor () async -> Void,
        onRestored: @escaping @MainActor () async -> Void
    ) {
        guard operation == nil, let value = prepared, let report = confirmation else { return }
        isRestoring = true
        confirmation = nil
        prepared = nil
        let service = self.service
        operation = Task { [weak self] in
            defer {
                self?.isRestoring = false
                self?.operation = nil
            }
            do {
                await beforeCommit()
                try Task.checkCancellation()
                let result = try await service.restore(value, confirmed: report)
                self?.completed = result
                await onRestored()
            } catch is CancellationError {
                // A cancellation before the commit leaves the database unchanged.
            } catch {
                if !Task.isCancelled { self?.show(error) }
            }
            await service.discard(value)
        }
    }

    func cancel() {
        operation?.cancel()
        if let value = prepared {
            prepared = nil
            confirmation = nil
            let service = self.service
            operation = Task { [weak self] in
                await service.discard(value)
                self?.operation = nil
            }
        }
    }

    func reset() {
        cancel()
        completed = nil
        errorMessage = nil
    }

    func clearError() { errorMessage = nil }

    func fileSelectionFailed() {
        errorMessage = AppLocalization.string("无法读取所选备份。")
    }

    private func show(_ error: Error) {
        let key: String
        switch error {
        case BackupEnvelope.Failure.authenticationFailed:
            key = "密码不正确，或备份已损坏。"
        case BackupEnvelope.Failure.unsupportedVersion:
            key = "此备份格式版本不受支持。"
        case BackupEnvelope.Failure.capacityExceeded:
            key = "备份超过容量限制，或设备空间不足。"
        case BackupRecordMerge.Failure.lockedCharacterConflict, BackupRecordMerge.Failure.conflictingRecordIdentity:
            key = "备份包含与本机身份冲突的记录。"
        case LocalMediaStore.RestoreFailure.conflictingFile:
            key = "备份媒体与本机同路径文件的内容不同。"
        case BackupRestoreService.Failure.localDataChanged:
            key = "本机数据已变化，请重新验证备份后再恢复。"
        default:
            key = "无法恢复备份。请检查文件完整性和设备空间。"
        }
        errorMessage = AppLocalization.string(key)
    }
}
