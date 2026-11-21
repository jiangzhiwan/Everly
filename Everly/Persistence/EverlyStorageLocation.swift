import Foundation

/// The new test version has its own business data without removing old data.
struct EverlyStorageLocation {
    let directory: URL

    var database: URL { directory.appendingPathComponent("Everly.store") }

    init(applicationSupportURL: URL) {
        directory = applicationSupportURL.appendingPathComponent("EverlyLocal", isDirectory: true)
    }

    static func live(fileManager: FileManager = .default) throws -> Self {
        let applicationSupportURL = try fileManager.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        return Self(applicationSupportURL: applicationSupportURL)
    }
}
