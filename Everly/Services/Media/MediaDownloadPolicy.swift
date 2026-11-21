import Foundation

/// Provides the current user choice for remote media downloads without retaining UI state.
protocol MediaDownloadPolicyProviding: Sendable {
    var allowsCellularDownloads: Bool { get }
    func configure(_ request: inout URLRequest)
}

protocol MediaDownloadPolicyManaging: MediaDownloadPolicyProviding {
    func update(allowsCellularDownloads: Bool)
}

/// A lock-backed policy shared by long-lived download services and updated after settings persist.
final class MediaDownloadPolicy: MediaDownloadPolicyManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var storedAllowsCellularDownloads: Bool

    init(allowsCellularDownloads: Bool = false) {
        storedAllowsCellularDownloads = allowsCellularDownloads
    }

    var allowsCellularDownloads: Bool {
        lock.withLock { storedAllowsCellularDownloads }
    }

    func update(allowsCellularDownloads: Bool) {
        lock.withLock {
            storedAllowsCellularDownloads = allowsCellularDownloads
        }
    }

    func configure(_ request: inout URLRequest) {
        let allowsCellular = allowsCellularDownloads
        request.allowsCellularAccess = allowsCellular
        request.allowsExpensiveNetworkAccess = allowsCellular
    }
}
