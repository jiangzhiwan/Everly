import Foundation
import Observation

@MainActor
@Observable
final class VisibleContentSearchViewModel {
    enum State {
        case idle
        case loading
        case loaded(VisibleSearchResultPage)
        case failed
    }

    private(set) var state = State.idle
    private let service: VisibleContentSearchService
    private var activeRequestID: UUID?

    init(service: VisibleContentSearchService) {
        self.service = service
    }

    func search(query: VisibleSearchQuery, after cursor: VisibleSearchCursor) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        activeRequestID = id
        state = .loading
        do {
            let page = try await service.search(query: query, after: cursor)
            guard activeRequestID == id, !Task.isCancelled else { return }
            state = .loaded(page)
        } catch is CancellationError {
            if activeRequestID == id { state = .idle }
        } catch {
            if activeRequestID == id, !Task.isCancelled { state = .failed }
        }
    }

    func reset() {
        activeRequestID = nil
        state = .idle
    }

    func content(id: VisibleContentID) throws -> VisibleContent? {
        try service.content(id: id)
    }
}
