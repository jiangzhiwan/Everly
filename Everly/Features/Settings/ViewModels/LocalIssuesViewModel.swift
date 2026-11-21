import Foundation
import Observation

@MainActor
@Observable
final class LocalIssuesViewModel {
    private let recorder: LocalIssueRecorder
    private(set) var entries: [LocalIssueRecorder.Entry] = []
    private(set) var isWorking = false
    private(set) var errorMessage: String?

    init(recorder: LocalIssueRecorder) { self.recorder = recorder }

    func load() async { await perform { try await self.recorder.entries() } }

    func save(_ category: LocalIssueRecorder.Category) async {
        await perform { try await self.recorder.record(category) }
    }

    func clear() async {
        await perform {
            try await self.recorder.clear()
            return []
        }
    }

    func dismissError() { errorMessage = nil }

    private func perform(_ action: () async throws -> [LocalIssueRecorder.Entry]) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            entries = try await action()
        } catch is CancellationError {
            return
        } catch {
            errorMessage = EverlyError.persistenceFailed.localizedDescription
        }
    }
}
