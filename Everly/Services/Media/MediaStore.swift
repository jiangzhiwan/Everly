import Foundation
import CryptoKit

struct StoredMediaFile: Equatable, Sendable {
    let relativePath: String
    let byteCount: Int64
}

/// Identifies files moved into the media store's recoverable deletion area.
struct MediaDeletionTransaction: Equatable, Sendable {
    let id: String
    let relativePaths: [String]
}

enum MediaPathIdentity {
    /// Conservatively treats case and Unicode aliases as the same file during cleanup.
    static func comparisonKey(_ path: String) -> String {
        path.lowercased().precomposedStringWithCanonicalMapping
    }
}

protocol MediaStoring: Sendable {
    func save(_ data: Data, kind: AttachmentKind, fileExtension: String) async throws -> StoredMediaFile
    func data(for relativePath: String) async throws -> Data
    func delete(relativePath: String) async throws
    func stageDeletion(relativePaths: [String]) async throws -> MediaDeletionTransaction
    func commitDeletion(_ transaction: MediaDeletionTransaction) async throws
    func rollbackDeletion(_ transaction: MediaDeletionTransaction) async throws
    func pendingDeletionTransactions() async throws -> [MediaDeletionTransaction]
    func storageUsage(kind: AttachmentKind?) async throws -> Int64
    func removeOrphanedFiles(keeping relativePaths: Set<String>) async throws
    /// Validated in-store URL for previews and sharing; stores without direct
    /// URL access throw instead of pretending to expose a file.
    func fileURL(for relativePath: String) async throws -> URL
}

extension MediaStoring {
    func fileURL(for relativePath: String) async throws -> URL {
        throw EverlyError.mediaFileMissing
    }
}

protocol BackupMediaInstalling: Sendable {
    func installRestoreMedia(
        _ files: [BackupManifest.MediaEntry], from directory: URL, retiring: Set<String>
    ) async throws
    func reconcileRestoreMedia(keeping references: Set<String>) async throws
}

/// Owns media below one application-support directory and rejects paths escaping it.
actor LocalMediaStore: MediaStoring, BackupMediaInstalling {
    private enum DirectoryName {
        static let root = "Media"
        static let images = "Images"
        static let audio = "Audio"
        static let files = DocumentAttachmentLimits.originalsDirectory
        static let pendingDeletion = ".PendingDeletion"
        static let media = [images, audio, files]
    }

    private let fileManager: FileManager
    private let rootURL: URL

    init(fileManager: FileManager = .default, applicationSupportURL: URL? = nil) throws {
        self.fileManager = fileManager

        let supportURL: URL
        if let applicationSupportURL {
            supportURL = applicationSupportURL
        } else {
            supportURL = try fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
        }

        let root = supportURL.resolvingSymlinksInPath().appendingPathComponent(DirectoryName.root, isDirectory: true)
        rootURL = root
        try Self.createControlledDirectory(root, fileManager: fileManager)
        for name in DirectoryName.media + [DirectoryName.pendingDeletion] {
            try Self.createControlledDirectory(root.appendingPathComponent(name, isDirectory: true), fileManager: fileManager)
        }
    }

    func save(_ data: Data, kind: AttachmentKind, fileExtension: String) async throws -> StoredMediaFile {
        try Task.checkCancellation()
        guard !data.isEmpty else {
            throw EverlyError.invalidInput(AppLocalization.string("不能保存空的媒体文件。"))
        }
        if kind == .file && data.count > DocumentAttachmentLimits.maximumBytes {
            throw EverlyError.invalidInput(AppLocalization.string("附件文件不能超过 25 MB。"))
        }

        let sanitizedExtension = fileExtension
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            .lowercased()
        guard !sanitizedExtension.isEmpty, sanitizedExtension.utf8.count <= 16,
              sanitizedExtension.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw EverlyError.invalidInput(AppLocalization.string("媒体文件扩展名无效。"))
        }

        let directoryName = directoryName(for: kind)
        let fileName = "\(UUID().uuidString).\(sanitizedExtension)"
        let relativePath = "\(directoryName)/\(fileName)"
        let destinationURL = try validatedURL(for: relativePath)

        do {
            try data.write(to: destinationURL, options: .atomic)
            return StoredMediaFile(relativePath: relativePath, byteCount: Int64(data.count))
        } catch {
            throw EverlyError.mediaWriteFailed
        }
    }

    func data(for relativePath: String) async throws -> Data {
        let fileURL = try validatedURL(for: relativePath)
        guard fileManager.fileExists(atPath: fileURL.path) else {
            throw EverlyError.mediaFileMissing
        }

        do {
            return try Data(contentsOf: fileURL)
        } catch {
            throw EverlyError.mediaFileMissing
        }
    }

    func fileURL(for relativePath: String) async throws -> URL {
        let fileURL = try validatedURL(for: relativePath)
        guard fileManager.fileExists(atPath: fileURL.path) else {
            throw EverlyError.mediaFileMissing
        }
        return fileURL
    }

    func delete(relativePath: String) async throws {
        let transaction = try await stageDeletion(relativePaths: [relativePath])
        try await commitDeletion(transaction)
    }

    func stageDeletion(relativePaths: [String]) async throws -> MediaDeletionTransaction {
        let uniquePaths = Array(Set(relativePaths)).sorted()
        let transaction = MediaDeletionTransaction(
            id: UUID().uuidString,
            relativePaths: uniquePaths
        )
        let transactionURL = try pendingDeletionURL(transaction)
        let sources = try uniquePaths.map { path in (path, try validatedURL(for: path)) }
        do {
            try fileManager.createDirectory(at: transactionURL, withIntermediateDirectories: true)
            for (path, sourceURL) in sources {
                guard fileManager.fileExists(atPath: sourceURL.path) else { continue }
                let destinationURL = transactionURL.appendingPathComponent(path)
                // An alias may already have copied the same file into this transaction.
                guard !fileManager.fileExists(atPath: destinationURL.path) else { continue }
                try fileManager.createDirectory(
                    at: destinationURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try fileManager.copyItem(at: sourceURL, to: destinationURL)
            }
            return transaction
        } catch {
            try? fileManager.removeItem(at: transactionURL)
            throw EverlyError.mediaDeleteFailed
        }
    }

    func commitDeletion(_ transaction: MediaDeletionTransaction) async throws {
        let transactionURL = try pendingDeletionURL(transaction)
        guard fileManager.fileExists(atPath: transactionURL.path) else { return }
        let sources = try transaction.relativePaths.map(validatedURL(for:))
        do {
            for sourceURL in sources {
                if fileManager.fileExists(atPath: sourceURL.path) {
                    try fileManager.removeItem(at: sourceURL)
                }
            }
            try fileManager.removeItem(at: transactionURL)
        } catch {
            throw EverlyError.mediaDeleteFailed
        }
    }

    func rollbackDeletion(_ transaction: MediaDeletionTransaction) async throws {
        let transactionURL = try pendingDeletionURL(transaction)
        guard fileManager.fileExists(atPath: transactionURL.path) else { return }
        do {
            try fileManager.removeItem(at: transactionURL)
        } catch {
            throw EverlyError.mediaDeleteFailed
        }
    }

    func pendingDeletionTransactions() async throws -> [MediaDeletionTransaction] {
        let pendingURL = rootURL.appendingPathComponent(DirectoryName.pendingDeletion, isDirectory: true)
        try Self.rejectLink(pendingURL, fileManager: fileManager)
        let transactionURLs = try fileManager.contentsOfDirectory(
            at: pendingURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        return try transactionURLs.compactMap { transactionURL in
            guard UUID(uuidString: transactionURL.lastPathComponent) != nil else { return nil }
            try Self.rejectLink(transactionURL, fileManager: fileManager)
            guard try transactionURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                return nil
            }
            let paths = try fileURLs(below: transactionURL).compactMap { fileURL -> String? in
                let rootPath = transactionURL.standardizedFileURL.path + "/"
                let filePath = fileURL.standardizedFileURL.path
                guard filePath.hasPrefix(rootPath) else { return nil }
                return String(filePath.dropFirst(rootPath.count))
            }.sorted()
            return MediaDeletionTransaction(
                id: transactionURL.lastPathComponent,
                relativePaths: paths
            )
        }
    }

    func storageUsage(kind: AttachmentKind?) async throws -> Int64 {
        let paths = try storedFileURLs(in: kind.map { [directoryName(for: $0)] } ?? DirectoryName.media)
        return try paths.reduce(into: Int64.zero) { total, fileURL in
            let values = try fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
    }

    func removeOrphanedFiles(keeping relativePaths: Set<String>) async throws {
        let retainedKeys = Set(try relativePaths.map { path in
            let url = try validatedURL(for: path)
            return MediaPathIdentity.comparisonKey(url.standardizedFileURL.path)
        })

        for fileURL in try storedFileURLs(in: DirectoryName.media) {
            let key = MediaPathIdentity.comparisonKey(fileURL.standardizedFileURL.path)
            guard !retainedKeys.contains(key) else { continue }
            do {
                try fileManager.removeItem(at: fileURL)
            } catch {
                throw EverlyError.mediaDeleteFailed
            }
        }
    }

    private func directoryName(for kind: AttachmentKind) -> String {
        switch kind {
        case .image: DirectoryName.images
        case .audio: DirectoryName.audio
        case .file: DirectoryName.files
        }
    }

    private func validatedURL(for relativePath: String) throws -> URL {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 2,
              DirectoryName.media.contains(String(components[0])),
              !components[1].isEmpty, !components[1].hasPrefix("."),
              !components[1].contains("\\"),
              components[1].unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            throw EverlyError.invalidInput(AppLocalization.string("媒体文件路径无效。"))
        }
        let parent = rootURL.appendingPathComponent(String(components[0]), isDirectory: true)
        let candidate = parent.appendingPathComponent(String(components[1]))
        try Self.rejectLink(rootURL, fileManager: fileManager)
        try Self.rejectLink(parent, fileManager: fileManager)
        try Self.rejectLink(candidate, fileManager: fileManager)
        if fileManager.fileExists(atPath: candidate.path),
           try candidate.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile != true {
            throw EverlyError.invalidInput(AppLocalization.string("媒体文件路径无效。"))
        }
        return candidate
    }

    private func pendingDeletionURL(_ transaction: MediaDeletionTransaction) throws -> URL {
        guard UUID(uuidString: transaction.id) != nil else { throw EverlyError.mediaDeleteFailed }
        let parent = rootURL.appendingPathComponent(DirectoryName.pendingDeletion, isDirectory: true)
        let url = parent.appendingPathComponent(transaction.id, isDirectory: true)
        try Self.rejectLink(rootURL, fileManager: fileManager)
        try Self.rejectLink(parent, fileManager: fileManager)
        try Self.rejectLink(url, fileManager: fileManager)
        return url
    }

    private func storedFileURLs(in directories: [String]) throws -> [URL] {
        try Self.rejectLink(rootURL, fileManager: fileManager)
        return try directories.flatMap { name in
            let directory = rootURL.appendingPathComponent(name, isDirectory: true)
            try Self.rejectLink(directory, fileManager: fileManager)
            return try fileURLs(below: directory)
        }
    }

    private static func createControlledDirectory(_ url: URL, fileManager: FileManager) throws {
        try rejectLink(url, fileManager: fileManager)
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private static func rejectLink(_ url: URL, fileManager: FileManager) throws {
        if (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) != nil {
            throw EverlyError.invalidInput(AppLocalization.string("媒体文件路径无效。"))
        }
    }

    private func fileURLs(below directoryURL: URL) throws -> [URL] {
        guard let enumerator = fileManager.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return enumerator.compactMap { item in
            guard let url = item as? URL else { return nil }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values?.isRegularFile == true && values?.isSymbolicLink != true ? url : nil
        }
    }
}

extension LocalMediaStore {
    enum RestoreFailure: Error {
        case interruptedRestorePending
        case conflictingFile
        case invalidStagedFile
    }

    private struct RestoreJournal: Codable {
        let candidates: [String]
    }

    private var restoreJournalURL: URL {
        rootURL.appendingPathComponent(".PendingRestore.json")
    }

    /// Journal both new and retired paths before changing the live media tree.
    /// Only new paths are installed, and an existing file is never overwritten.
    func installRestoreMedia(
        _ files: [BackupManifest.MediaEntry], from directory: URL, retiring: Set<String>
    ) throws {
        try Self.rejectLink(restoreJournalURL, fileManager: fileManager)
        guard !fileManager.fileExists(atPath: restoreJournalURL.path) else {
            throw RestoreFailure.interruptedRestorePending
        }
        let occupied = Dictionary(grouping: try storedFileURLs(in: DirectoryName.media)) {
            MediaPathIdentity.comparisonKey($0.path)
        }
        var additions: [(path: String, source: URL, destination: URL)] = []
        for file in files {
            try Task.checkCancellation()
            guard BackupManifest.isValidMediaPath(file.path) else { throw RestoreFailure.invalidStagedFile }
            let destination = try validatedURL(for: file.path)
            let aliases = occupied[MediaPathIdentity.comparisonKey(destination.path)] ?? []
            if !aliases.isEmpty || fileManager.fileExists(atPath: destination.path) {
                guard aliases.count == 1, fileManager.fileExists(atPath: destination.path),
                      try matches(file, at: destination) else { throw RestoreFailure.conflictingFile }
                continue
            }
            let source = directory.appendingPathComponent(file.path)
            try Self.rejectLink(source.deletingLastPathComponent(), fileManager: fileManager)
            guard try matches(file, at: source) else { throw RestoreFailure.invalidStagedFile }
            additions.append((file.path, source, destination))
        }
        let candidates = retiring.union(additions.map(\.path))
        guard !candidates.isEmpty else { return }
        for path in candidates { _ = try validatedURL(for: path) }
        try JSONEncoder().encode(RestoreJournal(candidates: candidates.sorted()))
            .write(to: restoreJournalURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        let journal = try FileHandle(forWritingTo: restoreJournalURL)
        do {
            try journal.synchronize()
            try journal.close()
        } catch {
            do { try journal.close() } catch {
                SafeLogger(category: "BackupRestoreMedia").error("Restore journal handle could not be closed.")
            }
            throw error
        }
        for file in additions {
            try Task.checkCancellation()
            // A hard link installs the complete staged file atomically. Both
            // directories are in the app container and share a volume.
            try fileManager.linkItem(at: file.source, to: file.destination)
        }
    }

    /// Safe both before and after the database commit. Retain any path still
    /// used by the authoritative database, including case and Unicode aliases.
    func reconcileRestoreMedia(keeping references: Set<String>) throws {
        try Self.rejectLink(restoreJournalURL, fileManager: fileManager)
        guard fileManager.fileExists(atPath: restoreJournalURL.path) else { return }
        let journal = try JSONDecoder().decode(RestoreJournal.self, from: Data(contentsOf: restoreJournalURL))
        let retaining = Set(references.map(MediaPathIdentity.comparisonKey))
        for path in journal.candidates where !retaining.contains(MediaPathIdentity.comparisonKey(path)) {
            let url = try validatedURL(for: path)
            if fileManager.fileExists(atPath: url.path) {
                try fileManager.removeItem(at: url)
            }
        }
        try fileManager.removeItem(at: restoreJournalURL)
    }

    private func matches(_ expected: BackupManifest.MediaEntry, at url: URL) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, Int64(size) == expected.byteCount else { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer {
            do { try handle.close() } catch {
                SafeLogger(category: "BackupRestoreMedia").error("Restore media handle could not be closed.")
            }
        }
        var hash = SHA256()
        var read: Int64 = 0
        while let bytes = try handle.read(upToCount: BackupEnvelope.maximumFrameBytes), !bytes.isEmpty {
            try Task.checkCancellation()
            read += Int64(bytes.count)
            guard read <= expected.byteCount else { return false }
            hash.update(data: bytes)
        }
        return read == expected.byteCount && Data(hash.finalize()) == expected.sha256
    }
}
