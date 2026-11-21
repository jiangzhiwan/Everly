import Foundation

@MainActor
protocol AdultConfirmationStoring {
    func read() throws -> AdultConfirmation?
    func save(_ confirmation: AdultConfirmation) throws
}

/// Independent device gate; no birth date, identity information, business backup or provider call.
struct LocalAdultConfirmationStore: AdultConfirmationStoring {
    private let location: () throws -> EverlyStorageLocation
    private static let filename = "AdultConfirmation.json"
    private static let maximumRecordBytes = 1024

    init(location: @escaping () throws -> EverlyStorageLocation = { try EverlyStorageLocation.live() }) {
        self.location = location
    }

    func read() throws -> AdultConfirmation? {
        let file = try location().directory.appendingPathComponent(Self.filename)
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { handle.closeFile() }
            guard let data = try handle.read(upToCount: Self.maximumRecordBytes + 1),
                  data.count <= Self.maximumRecordBytes else { throw EverlyError.persistenceFailed }
            return try JSONDecoder().decode(AdultConfirmation.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    func save(_ confirmation: AdultConfirmation) throws {
        let directory = try location().directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent(Self.filename)
        try JSONEncoder().encode(confirmation).write(to: file, options: .atomic)
    }
}
