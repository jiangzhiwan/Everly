import CryptoKit
import Foundation

struct BackupManifest: Codable, Sendable {
    static let currentVersion = 1
    let version: Int
    let createdAt: Date
    let business: BackupBusinessSnapshot
    let media: [MediaEntry]

    struct MediaEntry: Codable, Equatable, Sendable {
        let path: String
        let byteCount: Int64
        let sha256: Data
    }

    func validateFileList() throws {
        guard version == Self.currentVersion else { throw BackupEnvelope.Failure.unsupportedVersion }
        guard createdAt.timeIntervalSinceReferenceDate.isFinite,
              media.count <= BackupArchive.maximumFiles else {
            throw BackupEnvelope.Failure.capacityExceeded
        }
        var pathKeys: Set<String> = []
        var total: Int64 = 0
        for file in media {
            guard Self.isValidMediaPath(file.path),
                  pathKeys.insert(MediaPathIdentity.comparisonKey(file.path)).inserted,
                  file.sha256.count == SHA256.byteCount else {
                throw BackupArchive.Failure.invalidMediaList
            }
            guard file.byteCount > 0, file.byteCount <= BackupEnvelope.maximumPayloadBytes - total else {
                throw BackupEnvelope.Failure.capacityExceeded
            }
            total += file.byteCount
        }
        guard Set(media.map(\.path)) == business.mediaPaths else {
            throw BackupArchive.Failure.invalidMediaList
        }
    }

    static func isValidMediaPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2
            && ["Images", "Audio", DocumentAttachmentLimits.originalsDirectory].contains(String(parts[0]))
            && !parts[1].isEmpty && parts[1].utf8.count <= 255 && !parts[1].hasPrefix(".")
            && !parts[1].contains("\\")
            && parts[1].unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}

/// Encodes the allowlisted snapshot and file bytes on a background actor.
/// Prepares verified imports in a private, file-protected staging directory.
actor BackupArchive {
    enum Failure: Error, Equatable {
        case invalidMediaList
        case mediaChanged
        case invalidManifest
        case outputUnavailable
    }

    enum Progress: Sendable {
        case checkingMedia(completedFiles: Int, totalFiles: Int)
        case encrypting(completedFiles: Int, totalFiles: Int)
    }

    struct PreparedImport: Sendable {
        let id: UUID
        let manifest: BackupManifest
        let mediaDirectory: URL
    }

    static let maximumFiles = 10_000
    private static let maximumManifestBytes = 32 * 1_048_576

    private let exportsDirectory: URL
    private let importsDirectory: URL
    private var preparedID: UUID?
    private let mediaStore: any MediaStoring
    private let logger = SafeLogger(category: "BackupArchive")

    init(mediaStore: any MediaStoring, workingDirectory: URL = FileManager.default.temporaryDirectory) {
        self.mediaStore = mediaStore
        exportsDirectory = workingDirectory.appendingPathComponent("EverlyBackupExports", isDirectory: true)
        importsDirectory = workingDirectory.appendingPathComponent("EverlyBackupImports", isDirectory: true)
    }

    /// Produces one encrypted temporary file owned by the caller after success.
    func export(
        _ snapshot: BackupBusinessSnapshot,
        password: String,
        createdAt: Date = .now,
        progress: @Sendable (Progress) async -> Void = { _ in }
    ) async throws -> URL {
        let paths = snapshot.mediaPaths.sorted()
        guard paths.count <= Self.maximumFiles else { throw BackupEnvelope.Failure.capacityExceeded }
        var files: [(BackupManifest.MediaEntry, URL)] = []
        var remaining = BackupEnvelope.maximumPayloadBytes
        await progress(.checkingMedia(completedFiles: 0, totalFiles: paths.count))
        for path in paths {
            try Task.checkCancellation()
            guard BackupManifest.isValidMediaPath(path) else { throw Failure.invalidMediaList }
            let source = try await mediaStore.fileURL(for: path)
            let size = try fileSize(source)
            guard size > 0, size <= remaining else { throw BackupEnvelope.Failure.capacityExceeded }
            let hash = try streamSource(source, byteCount: size) { _ in }
            files.append((.init(path: path, byteCount: size, sha256: hash), source))
            remaining -= size
            await progress(.checkingMedia(completedFiles: files.count, totalFiles: paths.count))
        }

        let manifest = BackupManifest(
            version: BackupManifest.currentVersion, createdAt: createdAt, business: snapshot, media: files.map(\.0)
        )
        try manifest.validateFileList()
        let encoded = try JSONEncoder().encode(manifest)
        guard encoded.count <= Self.maximumManifestBytes, Int64(encoded.count) + 4 <= remaining else {
            throw BackupEnvelope.Failure.capacityExceeded
        }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: exportsDirectory, withIntermediateDirectories: true)
        let destination = exportsDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("everlybackup")
        try Data().write(to: destination, options: [.withoutOverwriting, .completeFileProtection])
        do {
            let handle = try FileHandle(forWritingTo: destination)
            defer { close(handle) }
            await progress(.encrypting(completedFiles: 0, totalFiles: files.count))
            var writer = try BackupEnvelope.Writer(file: handle, password: password)
            try writer.writeFrame(binaryLength(encoded.count))
            for start in stride(from: 0, to: encoded.count, by: BackupEnvelope.maximumFrameBytes) {
                let end = min(encoded.count, start + BackupEnvelope.maximumFrameBytes)
                try writer.writeFrame(encoded.subdata(in: start..<end))
            }
            for (index, file) in files.enumerated() {
                let (entry, source) = file
                let current = try streamSource(source, byteCount: entry.byteCount) { try writer.writeFrame($0) }
                guard current == entry.sha256 else { throw Failure.mediaChanged }
                await progress(.encrypting(completedFiles: index + 1, totalFiles: files.count))
            }
            try writer.finish()
            try handle.synchronize()
            return destination
        } catch {
            do {
                try FileManager.default.removeItem(at: destination)
            } catch {
                logger.error("Incomplete encrypted export cleanup requires a retry.")
            }
            throw error
        }
    }

    func discardExport(_ url: URL) {
        guard isExportURL(url) else { return }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            logger.error("Encrypted export cleanup requires a retry.")
        }
    }

    /// Startup recovery also handles termination while exporting or sharing.
    func removeStaleExports(at date: Date = .now) {
        guard FileManager.default.fileExists(atPath: exportsDirectory.path) else { return }
        do {
            let urls = try FileManager.default.contentsOfDirectory(
                at: exportsDirectory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
            )
            let cutoff = date.addingTimeInterval(-86_400)
            for url in urls where isExportURL(url) {
                if let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   modified < cutoff {
                    discardExport(url)
                }
            }
        } catch {
            logger.error("Stale encrypted exports could not be checked.")
        }
    }

    private func isExportURL(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL.path == exportsDirectory.standardizedFileURL.path
            && url.pathExtension == "everlybackup"
            && UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil
    }

    /// Read-only verification does not leave any decoded bytes on disk.
    func verify(at url: URL, password: String) throws -> BackupManifest {
        try readArchive(at: url, password: password, staging: nil)
    }

    func prepareImport(at url: URL, password: String) throws -> PreparedImport {
        guard preparedID == nil else { throw Failure.outputUnavailable }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let id = UUID()
        let directory = importsDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let manifest = try readArchive(at: url, password: password, staging: directory)
            try BackupSnapshotValidation.validate(manifest.business)
            try Task.checkCancellation()
            preparedID = id
            return PreparedImport(id: id, manifest: manifest, mediaDirectory: directory)
        } catch {
            removeImportDirectory(directory)
            throw error
        }
    }

    func discardImport(_ value: PreparedImport) {
        guard value.id == preparedID else { return }
        removeImportDirectory(value.mediaDirectory)
        preparedID = nil
    }

    func removeAbandonedImports() {
        guard preparedID == nil else { return }
        removeImportDirectory(importsDirectory)
    }

    private func removeImportDirectory(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            logger.error("Backup import staging cleanup requires a retry.")
        }
    }

    private func readArchive(at url: URL, password: String, staging: URL?) throws -> BackupManifest {
        let size = try fileSize(url)
        let maximumSize = BackupEnvelope.maximumPayloadBytes + Int64(BackupEnvelope.maximumFrameCount) * 32 + 30
        guard size > 0, size <= maximumSize else { throw BackupEnvelope.Failure.capacityExceeded }
        let handle = try FileHandle(forReadingFrom: url)
        defer { close(handle) }
        var reader = try BackupEnvelope.Reader(file: handle, password: password)
        guard let header = try reader.readFrame(), header.count == MemoryLayout<UInt32>.size else {
            throw Failure.invalidManifest
        }
        let length = Int(header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        guard length > 0, length <= Self.maximumManifestBytes else { throw BackupEnvelope.Failure.capacityExceeded }
        var encoded = Data()
        try readPayload(length: Int64(length), reader: &reader) { encoded.append($0) }
        let manifest: BackupManifest
        do {
            manifest = try JSONDecoder().decode(BackupManifest.self, from: encoded)
        } catch {
            throw Failure.invalidManifest
        }
        try manifest.validateFileList()
        if let staging {
            let required = manifest.media.reduce(Int64.zero) { $0 + $1.byteCount }
            let free = try staging.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage
            if let free, required > free { throw BackupEnvelope.Failure.capacityExceeded }
        }
        for entry in manifest.media {
            try verifyMedia(entry, reader: &reader, staging: staging)
        }
        guard try reader.readFrame() == nil else { throw Failure.invalidManifest }
        return manifest
    }

    private func verifyMedia(
        _ entry: BackupManifest.MediaEntry, reader: inout BackupEnvelope.Reader, staging: URL?
    ) throws {
        var handle: FileHandle?
        if let staging {
            let destination = staging.appendingPathComponent(entry.path)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: destination, options: [.withoutOverwriting, .completeFileProtection])
            handle = try FileHandle(forWritingTo: destination)
        }
        defer { if let handle { close(handle) } }
        var hasher = SHA256()
        try readPayload(length: entry.byteCount, reader: &reader) {
            try handle?.write(contentsOf: $0)
            hasher.update(data: $0)
        }
        guard Data(hasher.finalize()) == entry.sha256 else { throw Failure.mediaChanged }
        try handle?.synchronize()
    }

    private func readPayload(
        length: Int64, reader: inout BackupEnvelope.Reader, consume: (Data) throws -> Void
    ) throws {
        var remaining = length
        while remaining > 0 {
            guard let frame = try reader.readFrame(), Int64(frame.count) <= remaining else {
                throw Failure.invalidManifest
            }
            try consume(frame)
            remaining -= Int64(frame.count)
        }
    }

    private func streamSource(
        _ source: URL, byteCount: Int64, consume: (Data) throws -> Void
    ) throws -> Data {
        let handle = try FileHandle(forReadingFrom: source)
        defer { close(handle) }
        var remaining = byteCount
        var hasher = SHA256()
        while remaining > 0 {
            try Task.checkCancellation()
            let count = Int(min(remaining, Int64(BackupEnvelope.maximumFrameBytes)))
            guard let data = try handle.read(upToCount: count), !data.isEmpty else {
                throw Failure.mediaChanged
            }
            try consume(data)
            hasher.update(data: data)
            remaining -= Int64(data.count)
        }
        if let extra = try handle.read(upToCount: 1), !extra.isEmpty {
            throw Failure.mediaChanged
        }
        return Data(hasher.finalize())
    }

    private func close(_ handle: FileHandle) {
        do {
            try handle.close()
        } catch {
            logger.error("Backup file handle could not be closed.")
        }
    }

    private func fileSize(_ url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, let byteCount = values.fileSize else {
            throw Failure.invalidMediaList
        }
        return Int64(byteCount)
    }

    private func binaryLength(_ count: Int) -> Data {
        var length = UInt32(count).bigEndian
        return withUnsafeBytes(of: &length) { Data($0) }
    }
}
